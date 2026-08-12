import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../app/theme/tokens.dart';
import '../../core/database/app_database.dart';
import '../../core/models/collections.dart';
import '../../core/models/track.dart';
import '../../core/models/track_edit.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_input.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/app_surface.dart';
import '../../core/widgets/artwork.dart';
import '../../core/widgets/common.dart';
import '../../desktop/metadata/metadata_service.dart';
import '../../desktop/metadata/musicbrainz.dart';

/// Fixing an album's details, on the computer that owns the library.
///
/// One screen for the whole album rather than a dialog per song, because that
/// is the shape of the problem: an album arrives with the artist misspelt on
/// every track, or no year at all, and fixing that twelve times is twelve
/// chances to type it differently.
///
/// Nothing here writes to an audio file. Corrections live in the library index,
/// which is what lets a phone pick them up without re-downloading a note of
/// music. See [MetadataService].
class AlbumEditorScreen extends StatefulWidget {
  const AlbumEditorScreen({required this.albumKey, super.key});

  final String albumKey;

  @override
  State<AlbumEditorScreen> createState() => _AlbumEditorScreenState();
}

class _AlbumEditorScreenState extends State<AlbumEditorScreen> {
  final _album = TextEditingController();
  final _albumArtist = TextEditingController();
  final _year = TextEditingController();
  final _genre = TextEditingController();

  /// One controller per track, keyed by track id so a reload cannot shuffle
  /// half-typed titles between rows.
  final _titles = <String, TextEditingController>{};
  final _artists = <String, TextEditingController>{};
  final _numbers = <String, TextEditingController>{};

  bool _loaded = false;
  bool _dirty = false;

  List<ReleaseMatch> _matches = const [];
  bool _searched = false;

  @override
  void dispose() {
    _album.dispose();
    _albumArtist.dispose();
    _year.dispose();
    _genre.dispose();
    for (final c in [..._titles.values, ..._artists.values, ..._numbers.values]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Fills the form from the library, once, and again after a lookup is
  /// applied. Deliberately not on every rebuild — that would fight the cursor.
  void _load(Album album) {
    // Reloaded after a save or a lookup, so the previous set has to go — a
    // controller left behind keeps its listeners and its text alive for as
    // long as the screen is open.
    for (final c in [..._titles.values, ..._artists.values, ..._numbers.values]) {
      c.dispose();
    }
    _titles.clear();
    _artists.clear();
    _numbers.clear();

    _album.text = album.name;
    _albumArtist.text = album.artist;
    final years = album.tracks.map((t) => t.year).whereType<int>().toSet();
    _year.text = years.length == 1 ? '${years.first}' : '';
    final genres = album.tracks.map((t) => t.genre).whereType<String>().toSet();
    _genre.text = genres.length == 1 ? genres.first : '';

    for (final track in album.tracks) {
      _titles[track.id] = TextEditingController(text: track.title);
      _artists[track.id] = TextEditingController(text: track.artist);
      _numbers[track.id] =
          TextEditingController(text: track.trackNumber?.toString() ?? '');
    }
    _loaded = true;
  }

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryStore>();
    final metadata = context.watch<MetadataService>();
    final album = library.albumByKey(widget.albumKey);

    if (album == null) {
      return Scaffold(
        backgroundColor: AppColors.canvas,
        body: AppPage(
          title: 'Edit details',
          leading: AppIconButton(
            icon: AppIcons.back,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          body: const EmptyState(
            icon: Icons.album_rounded,
            title: 'That album is no longer here',
            message: 'It may have been removed from the music folder.',
          ),
        ),
      );
    }

    if (!_loaded) _load(album);

    final edited = album.tracks.where((t) => metadata.editFor(t) != null).length;

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: AppPage(
        title: 'Edit details',
        subtitle: album.name,
        leading: AppIconButton(
          icon: AppIcons.back,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        actions: [
          AppButton(
            label: 'Save',
            icon: Icons.check_rounded,
            onPressed: _dirty ? () => _save(album) : null,
          ),
        ],
        body: ListView(
          padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
          children: [
            _AlbumFields(
              album: _album,
              albumArtist: _albumArtist,
              year: _year,
              genre: _genre,
              artworkPath: album.artworkPath,
              albumKey: album.key,
              trackCount: album.tracks.length,
              editedCount: edited,
              onChanged: () => setState(() => _dirty = true),
              onRevert: edited == 0 ? null : () => _revert(album),
            ),
            const SizedBox(height: AppSpacing.lg),
            _LookupCard(
              album: album,
              matches: _matches,
              searched: _searched,
              onSearch: () => _search(album),
              onApply: (match) => _apply(album, match),
            ),
            const SizedBox(height: AppSpacing.lg),
            _TrackFields(
              album: album,
              titles: _titles,
              artists: _artists,
              numbers: _numbers,
              metadata: metadata,
              onChanged: () => setState(() => _dirty = true),
            ),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------------ saves

  void _save(Album album) {
    final metadata = context.read<MetadataService>();

    // One save for the whole screen: the album-wide boxes and every row at
    // once, so paired phones are told once that something moved rather than
    // once per song.
    metadata.applyEdits(
      album: album,
      albumWide: MetadataDraft(
        album: _album.text,
        albumArtist: _albumArtist.text,
        year: int.tryParse(_year.text.trim()),
        genre: _genre.text,
      ),
      perTrack: {
        for (final track in album.tracks)
          track.id: MetadataDraft(
            title: _titles[track.id]?.text,
            artist: _artists[track.id]?.text,
            trackNumber: int.tryParse(_numbers[track.id]?.text.trim() ?? ''),
          ),
      },
    );

    setState(() {
      _dirty = false;
      _loaded = false;
    });
    showAppMessage(context, 'Saved. Paired phones will pick this up.');
  }

  Future<void> _revert(Album album) async {
    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Use the files\' own tags?',
      message: 'Every correction on this album is discarded and the details go '
          'back to whatever the files say. Your music is not touched.',
      confirmLabel: 'Revert',
      isDestructive: true,
    );
    if (!confirmed || !mounted) return;

    context.read<MetadataService>().revert(album.tracks);
    setState(() {
      _loaded = false;
      _dirty = false;
    });
  }

  // ---------------------------------------------------------------- lookups

  Future<void> _search(Album album) async {
    final db = context.read<AppDatabase>();
    if (!db.getBoolSetting(SettingKeys.metadataLookup)) {
      final agreed = await showAdaptiveConfirm(
        context,
        title: 'Look this album up online?',
        message: 'This sends the album and artist name to MusicBrainz, the '
            'open music encyclopaedia. It is the only part of this app that '
            'reaches the internet for your library, it sends nothing else, and '
            'it stays off until you turn it on here.',
        confirmLabel: 'Turn on and search',
      );
      if (!agreed || !mounted) return;
      db.setBoolSetting(SettingKeys.metadataLookup, true);
    }

    final metadata = context.read<MetadataService>();
    final results = await metadata.search(album);
    if (!mounted) return;

    setState(() {
      _matches = results;
      _searched = true;
    });

    final error = metadata.error;
    if (error != null) showAppMessage(context, error, isError: true);
  }

  Future<void> _apply(Album album, ReleaseMatch match) async {
    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Use "${match.title}"?',
      message: 'Titles, track numbers, the album name, the artist and the year '
          'are taken from this release and matched to your songs in playing '
          'order. Nothing is written to your files, and you can revert it.',
      confirmLabel: 'Apply',
    );
    if (!confirmed || !mounted) return;

    final metadata = context.read<MetadataService>();
    final outcome = await metadata.applyRelease(album: album, release: match);
    if (!mounted) return;

    setState(() {
      _loaded = false;
      _dirty = false;
      _matches = const [];
      _searched = false;
    });

    final error = metadata.error;
    if (error != null) {
      showAppMessage(context, error, isError: true);
      return;
    }
    showAppMessage(
      context,
      outcome.note ??
          '${pluralize(outcome.tracksChanged, 'song')} updated'
              '${outcome.artworkChanged ? ', cover art too' : ''}.',
    );
  }
}

/// The fields that describe the album rather than any one song.
class _AlbumFields extends StatelessWidget {
  const _AlbumFields({
    required this.album,
    required this.albumArtist,
    required this.year,
    required this.genre,
    required this.artworkPath,
    required this.albumKey,
    required this.trackCount,
    required this.editedCount,
    required this.onChanged,
    required this.onRevert,
  });

  final TextEditingController album;
  final TextEditingController albumArtist;
  final TextEditingController year;
  final TextEditingController genre;
  final String? artworkPath;
  final String albumKey;
  final int trackCount;
  final int editedCount;
  final VoidCallback onChanged;
  final VoidCallback? onRevert;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Artwork(size: 96, path: artworkPath, seed: albumKey),
              const SizedBox(width: AppSpacing.lg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SectionHeader(
                      title: 'The album',
                      subtitle: 'Applied to every song on it',
                    ),
                    const SizedBox(height: AppSpacing.md),
                    AppTextField(
                      controller: album,
                      label: 'Album',
                      onChanged: (_) => onChanged(),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    AppTextField(
                      controller: albumArtist,
                      label: 'Album artist',
                      onChanged: (_) => onChanged(),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 120,
                child: AppTextField(
                  controller: year,
                  label: 'Year',
                  hint: '1979',
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(4),
                  ],
                  onChanged: (_) => onChanged(),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: AppTextField(
                  controller: genre,
                  label: 'Genre',
                  onChanged: (_) => onChanged(),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            editedCount == 0
                ? 'Showing what the files themselves say. '
                    '${pluralize(trackCount, 'song')} on this album.'
                : editedCount == trackCount
                    ? 'All ${pluralize(trackCount, 'song')} here '
                        '${trackCount == 1 ? 'is' : 'are'} showing a '
                        'correction rather than ${trackCount == 1 ? 'its' : 'their'} '
                        'own tags.'
                    : '$editedCount of ${pluralize(trackCount, 'song')} here '
                        '${editedCount == 1 ? 'is' : 'are'} showing a '
                        'correction rather than '
                        '${editedCount == 1 ? 'its' : 'their'} own tags.',
            style: AppText.caption,
          ),
          if (onRevert != null) ...[
            const SizedBox(height: AppSpacing.md),
            AppButton(
              label: 'Use the files\' tags',
              icon: Icons.undo_rounded,
              variant: AppButtonVariant.ghost,
              size: AppButtonSize.small,
              onPressed: onRevert,
            ),
          ],
        ],
      ),
    );
  }
}

/// The MusicBrainz half.
class _LookupCard extends StatelessWidget {
  const _LookupCard({
    required this.album,
    required this.matches,
    required this.searched,
    required this.onSearch,
    required this.onApply,
  });

  final Album album;
  final List<ReleaseMatch> matches;
  final bool searched;
  final VoidCallback onSearch;
  final ValueChanged<ReleaseMatch> onApply;

  @override
  Widget build(BuildContext context) {
    final metadata = context.watch<MetadataService>();

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(
            title: 'Look it up',
            subtitle: 'MusicBrainz — the open music encyclopaedia, no account '
                'and no key. Off until you ask for it.',
          ),
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              AppButton(
                label: 'Search MusicBrainz',
                icon: Icons.travel_explore_rounded,
                variant: AppButtonVariant.secondary,
                busy: metadata.isBusy,
                onPressed: metadata.isBusy ? null : onSearch,
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(
                  'Searches for "${album.name}" by ${album.artist}.',
                  style: AppText.caption,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          if (searched && matches.isEmpty && !metadata.isBusy) ...[
            const SizedBox(height: AppSpacing.lg),
            Text(
              'Nothing matched. The album or artist name here may be too far '
              'off to search with — correct them above and try again.',
              style: AppText.bodySm,
            ),
          ],
          if (matches.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.lg),
            Text(
              'Several pressings of the same record usually exist. The track '
              'count is the quickest way to tell which one is yours '
              '(${pluralize(album.tracks.length, 'song')} here).',
              style: AppText.caption,
            ),
            const SizedBox(height: AppSpacing.md),
            for (final match in matches) ...[
              _MatchRow(
                match: match,
                sameLength: match.trackCount == album.tracks.length,
                onApply: () => onApply(match),
              ),
              const Divider(height: 1, color: AppColors.border),
            ],
          ],
        ],
      ),
    );
  }
}

class _MatchRow extends StatelessWidget {
  const _MatchRow({
    required this.match,
    required this.sameLength,
    required this.onApply,
  });

  final ReleaseMatch match;
  final bool sameLength;
  final VoidCallback onApply;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        match.title,
                        style: AppText.titleSm,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (sameLength) ...[
                      const SizedBox(width: AppSpacing.sm),
                      const StatusPill(
                        label: 'SAME LENGTH',
                        color: AppColors.success,
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: AppSpacing.xxs),
                Text(
                  '${match.artist} · ${match.subtitle}',
                  style: AppText.caption,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          AppButton(
            label: 'Use this',
            variant: AppButtonVariant.ghost,
            size: AppButtonSize.small,
            onPressed: onApply,
          ),
        ],
      ),
    );
  }
}

/// One editable row per song.
class _TrackFields extends StatelessWidget {
  const _TrackFields({
    required this.album,
    required this.titles,
    required this.artists,
    required this.numbers,
    required this.metadata,
    required this.onChanged,
  });

  final Album album;
  final Map<String, TextEditingController> titles;
  final Map<String, TextEditingController> artists;
  final Map<String, TextEditingController> numbers;
  final MetadataService metadata;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final sorted = [...album.tracks]..sort(compareTracksInAlbum);

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(
            title: 'The songs',
            subtitle: 'Clear a box to go back to what the file says',
          ),
          const SizedBox(height: AppSpacing.lg),
          for (final track in sorted) ...[
            _TrackRow(
              track: track,
              number: numbers[track.id],
              title: titles[track.id],
              artist: artists[track.id],
              edit: metadata.editFor(track),
              onChanged: onChanged,
            ),
            const SizedBox(height: AppSpacing.md),
          ],
        ],
      ),
    );
  }
}

class _TrackRow extends StatelessWidget {
  const _TrackRow({
    required this.track,
    required this.number,
    required this.title,
    required this.artist,
    required this.edit,
    required this.onChanged,
  });

  final Track track;
  final TextEditingController? number;
  final TextEditingController? title;
  final TextEditingController? artist;
  final TrackEdit? edit;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 64,
          child: AppTextField(
            controller: number,
            hint: '#',
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(3),
            ],
            onChanged: (_) => onChanged(),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          flex: 3,
          child: AppTextField(
            controller: title,
            hint: 'Title',
            onChanged: (_) => onChanged(),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          flex: 2,
          child: AppTextField(
            controller: artist,
            hint: 'Artist',
            onChanged: (_) => onChanged(),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        SizedBox(
          width: 92,
          child: Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: edit == null
                ? Text('From file', style: AppText.caption)
                : Text(
                    EditSource.label(edit!.source),
                    style: AppText.caption.copyWith(color: AppColors.accent),
                    maxLines: 2,
                  ),
          ),
        ),
      ],
    );
  }
}
