import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../app/theme/tokens.dart';
import '../../core/database/app_database.dart';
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

/// Fixing one song's details, on the computer that owns the library.
///
/// The album editor is the right tool when a whole record arrived wrong, and
/// the wrong one when a single file did. Opening twelve rows to correct one
/// title makes the other eleven look like they are being asked about, and the
/// album-wide boxes at the top are a standing invitation to change something
/// nobody meant to touch. This screen asks about one song and nothing else.
///
/// The lookup here is for a *recording* rather than a release, which is the
/// same distinction in MusicBrainz's terms: the question being asked is "what
/// is this song", not "which pressing is this".
///
/// Nothing here writes to an audio file. Corrections live in the library index,
/// which is what lets a phone pick them up without re-downloading a note of
/// music. See [MetadataService].
class TrackEditorScreen extends StatefulWidget {
  const TrackEditorScreen({required this.trackId, super.key});

  final String trackId;

  @override
  State<TrackEditorScreen> createState() => _TrackEditorScreenState();
}

class _TrackEditorScreenState extends State<TrackEditorScreen> {
  final _title = TextEditingController();
  final _artist = TextEditingController();
  final _albumArtist = TextEditingController();
  final _album = TextEditingController();
  final _trackNumber = TextEditingController();
  final _discNumber = TextEditingController();
  final _year = TextEditingController();
  final _genre = TextEditingController();

  bool _loaded = false;
  bool _dirty = false;

  List<RecordingMatch> _matches = const [];
  bool _searched = false;

  @override
  void dispose() {
    _title.dispose();
    _artist.dispose();
    _albumArtist.dispose();
    _album.dispose();
    _trackNumber.dispose();
    _discNumber.dispose();
    _year.dispose();
    _genre.dispose();
    super.dispose();
  }

  /// Fills the form from the library, once, and again after a lookup is
  /// applied. Deliberately not on every rebuild — that would fight the cursor.
  void _load(Track track) {
    _title.text = track.title;
    _artist.text = track.artist;
    _albumArtist.text = track.albumArtist;
    _album.text = track.album;
    _trackNumber.text = track.trackNumber?.toString() ?? '';
    _discNumber.text = track.discNumber?.toString() ?? '';
    _year.text = track.year?.toString() ?? '';
    _genre.text = track.genre ?? '';
    _loaded = true;
  }

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryStore>();
    final metadata = context.watch<MetadataService>();
    final track = library.trackById(widget.trackId);

    if (track == null) {
      return Scaffold(
        backgroundColor: AppColors.canvas,
        body: AppPage(
          title: 'Edit song',
          leading: AppIconButton(
            icon: AppIcons.back,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          body: const EmptyState(
            icon: Icons.music_note_rounded,
            title: 'That song is no longer here',
            message: 'It may have been removed from the music folder.',
          ),
        ),
      );
    }

    if (!_loaded) _load(track);

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: AppPage(
        title: 'Edit song',
        subtitle: track.title,
        leading: AppIconButton(
          icon: AppIcons.back,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        actions: [
          AppButton(
            label: 'Save',
            icon: Icons.check_rounded,
            onPressed: _dirty ? () => _save(track) : null,
          ),
        ],
        body: ListView(
          padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
          children: [
            _SongFields(
              track: track,
              title: _title,
              artist: _artist,
              albumArtist: _albumArtist,
              album: _album,
              trackNumber: _trackNumber,
              discNumber: _discNumber,
              year: _year,
              genre: _genre,
              edit: metadata.editFor(track),
              onChanged: () => setState(() => _dirty = true),
              onRevert:
                  metadata.editFor(track) == null ? null : () => _revert(track),
            ),
            const SizedBox(height: AppSpacing.lg),
            _LookupCard(
              track: track,
              matches: _matches,
              searched: _searched,
              onSearch: () => _search(track),
              onApply: (match) => _apply(track, match),
            ),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------------ saves

  void _save(Track track) {
    context.read<MetadataService>().editTrack(
          track,
          MetadataDraft(
            title: _title.text,
            artist: _artist.text,
            albumArtist: _albumArtist.text,
            album: _album.text,
            trackNumber: int.tryParse(_trackNumber.text.trim()),
            discNumber: int.tryParse(_discNumber.text.trim()),
            year: int.tryParse(_year.text.trim()),
            genre: _genre.text,
          ),
        );

    setState(() {
      _dirty = false;
      _loaded = false;
    });
    showAppMessage(context, 'Saved. Paired phones will pick this up.');
  }

  Future<void> _revert(Track track) async {
    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Use the file\'s own tags?',
      message: 'Every correction on this song is discarded and the details go '
          'back to whatever the file says. Your music is not touched.',
      confirmLabel: 'Revert',
      isDestructive: true,
    );
    if (!confirmed || !mounted) return;

    context.read<MetadataService>().revert([track]);
    setState(() {
      _loaded = false;
      _dirty = false;
    });
  }

  // ---------------------------------------------------------------- lookups

  Future<void> _search(Track track) async {
    final db = context.read<AppDatabase>();
    if (!db.getBoolSetting(SettingKeys.metadataLookup)) {
      final agreed = await showAdaptiveConfirm(
        context,
        title: 'Look this song up online?',
        message: 'This sends the song, artist and album name to MusicBrainz, '
            'the open music encyclopaedia. It is the only part of this app that '
            'reaches the internet for your library, it sends nothing else, and '
            'it stays off until you turn it on here.',
        confirmLabel: 'Turn on and search',
      );
      if (!agreed || !mounted) return;
      db.setBoolSetting(SettingKeys.metadataLookup, true);
    }

    final metadata = context.read<MetadataService>();
    final results = await metadata.searchTrack(track);
    if (!mounted) return;

    setState(() {
      _matches = results;
      _searched = true;
    });

    final error = metadata.error;
    if (error != null) showAppMessage(context, error, isError: true);
  }

  Future<void> _apply(Track track, RecordingMatch match) async {
    // The album is worth spelling out. Taking it from the release a recording
    // was found on can move this song out of the album it currently sits with,
    // which is a bigger change than the person clicking "use this" is likely to
    // be picturing.
    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Use "${match.title}"?',
      message: 'The title, the artist'
          '${match.album == null ? '' : ', the album "${match.album}"'}'
          '${match.year == null ? '' : ' and the year ${match.year}'}'
          ' are taken from this recording. The track and disc numbers are left '
          'as they are, because a recording sits at a different position on '
          'every release it appears on. Nothing is written to your files, and '
          'you can revert it.',
      confirmLabel: 'Apply',
    );
    if (!confirmed || !mounted) return;

    context.read<MetadataService>().applyRecording(track: track, match: match);
    if (!mounted) return;

    setState(() {
      _loaded = false;
      _dirty = false;
      _matches = const [];
      _searched = false;
    });
    showAppMessage(context, 'Updated. Paired phones will pick this up.');
  }
}

/// Everything the library says about this one song.
class _SongFields extends StatelessWidget {
  const _SongFields({
    required this.track,
    required this.title,
    required this.artist,
    required this.albumArtist,
    required this.album,
    required this.trackNumber,
    required this.discNumber,
    required this.year,
    required this.genre,
    required this.edit,
    required this.onChanged,
    required this.onRevert,
  });

  final Track track;
  final TextEditingController title;
  final TextEditingController artist;
  final TextEditingController albumArtist;
  final TextEditingController album;
  final TextEditingController trackNumber;
  final TextEditingController discNumber;
  final TextEditingController year;
  final TextEditingController genre;
  final TrackEdit? edit;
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
              Artwork(size: 96, path: track.artworkPath, seed: track.albumKey),
              const SizedBox(width: AppSpacing.lg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SectionHeader(
                      title: 'The song',
                      subtitle: 'Clear a box to go back to what the file says',
                    ),
                    const SizedBox(height: AppSpacing.md),
                    AppTextField(
                      controller: title,
                      label: 'Title',
                      onChanged: (_) => onChanged(),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    AppTextField(
                      controller: artist,
                      label: 'Artist',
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
              Expanded(
                child: AppTextField(
                  controller: album,
                  label: 'Album',
                  onChanged: (_) => onChanged(),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: AppTextField(
                  controller: albumArtist,
                  label: 'Album artist',
                  onChanged: (_) => onChanged(),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 88,
                child: AppTextField(
                  controller: trackNumber,
                  label: 'Track',
                  hint: '#',
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(3),
                  ],
                  onChanged: (_) => onChanged(),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              SizedBox(
                width: 88,
                child: AppTextField(
                  controller: discNumber,
                  label: 'Disc',
                  hint: '#',
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(2),
                  ],
                  onChanged: (_) => onChanged(),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              SizedBox(
                width: 110,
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
            edit == null
                ? 'Showing what the file itself says. '
                    '${track.format.toUpperCase()}, '
                    '${formatDuration(track.duration)}.'
                : '${EditSource.label(edit!.source)}. '
                    '${track.format.toUpperCase()}, '
                    '${formatDuration(track.duration)}.',
            style: AppText.caption,
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            'Corrections are kept in this app\'s own library. Nothing is '
            'written into the audio file, so the copies on your phone never '
            'have to be downloaded again.',
            style: AppText.caption,
          ),
          if (onRevert != null) ...[
            const SizedBox(height: AppSpacing.md),
            AppButton(
              label: 'Use the file\'s tags',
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
    required this.track,
    required this.matches,
    required this.searched,
    required this.onSearch,
    required this.onApply,
  });

  final Track track;
  final List<RecordingMatch> matches;
  final bool searched;
  final VoidCallback onSearch;
  final ValueChanged<RecordingMatch> onApply;

  /// How far two running times may differ and still be called the same take.
  ///
  /// Rips, fades and a second of silence at the end move a length around by a
  /// little; a different arrangement moves it by a lot.
  static const _lengthTolerance = Duration(seconds: 3);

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
                  'Searches for "${track.title}" by ${track.artist}.',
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
              'Nothing matched. The title or artist here may be too far off to '
              'search with — correct them above and try again.',
              style: AppText.bodySm,
            ),
          ],
          if (matches.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.lg),
            Text(
              'The same song is often recorded more than once. The running '
              'time is the quickest way to tell which one is yours '
              '(${formatDuration(track.duration)} here).',
              style: AppText.caption,
            ),
            const SizedBox(height: AppSpacing.md),
            for (final match in matches) ...[
              _MatchRow(
                match: match,
                sameLength: match.length != null &&
                    (match.length! - track.duration).abs() <= _lengthTolerance,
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

  final RecordingMatch match;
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
                  match.subtitle.isEmpty
                      ? match.artist
                      : '${match.artist} · ${match.subtitle}',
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
