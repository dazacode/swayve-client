import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/database/app_database.dart';
import '../../core/models/track.dart';
import '../../core/models/track_edit.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/common.dart' hide EmptyState, SectionHeader;
import '../../design/design.dart';
import '../../desktop/metadata/metadata_service.dart';
import '../../core/metadata/musicbrainz.dart';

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
      return const _EditorShell(
        title: 'Edit song',
        body: EmptyState(
          headline: 'THAT SONG\nIS GONE.',
          message: 'It may have been removed from the music folder.',
          tone: EmptyTone.warning,
        ),
      );
    }

    if (!_loaded) _load(track);

    final gutter = Layout.gutter(Layout.of(context));
    final edit = metadata.editFor(track);

    return _EditorShell(
      title: 'Edit song',
      subtitle: track.title,
      actions: [
        FilledButton(
          onPressed: _dirty ? () => _save(track) : null,
          child: const Text('Save'),
        ),
      ],
      body: ListView(
        padding: EdgeInsets.fromLTRB(gutter, AppSpace.lg, gutter, AppSpace.xxl),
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
            edit: edit,
            onChanged: _markDirty,
            onRevert: edit == null ? null : () => _revert(track),
          ),
          const _SectionBreak(),
          _LookupSection(
            track: track,
            matches: _matches,
            searched: _searched,
            onSearch: () => _search(track),
            onApply: (match) => _apply(track, match),
          ),
        ],
      ),
    );
  }

  void _markDirty() {
    if (_dirty) return;
    setState(() => _dirty = true);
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

/// The frame every editor screen sits in.
///
/// Utility mode: a compact title rather than a hero, one primary action, and a
/// hairline between the header and the form. Nothing here is a card.
class _EditorShell extends StatelessWidget {
  const _EditorShell({
    required this.title,
    required this.body,
    this.subtitle,
    this.actions = const <Widget>[],
  });

  final String title;
  final String? subtitle;
  final Widget body;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final breakpoint = Layout.of(context);
    final gutter = Layout.gutter(breakpoint);

    return Scaffold(
      backgroundColor: context.music.canvas,
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                AppSpace.xs,
                AppSpace.xs,
                gutter,
                AppSpace.sm,
              ),
              child: Row(
                children: [
                  TransportButton(
                    icon: AppIcons.back,
                    semanticLabel: 'Back',
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: AppSpace.xs),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          style: AppType.section,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (subtitle != null)
                          Text(
                            subtitle!,
                            style: AppType.metadata
                                .copyWith(color: context.music.textSecondary),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                      ],
                    ),
                  ),
                  for (final action in actions) ...[
                    const SizedBox(width: AppSpace.md),
                    action,
                  ],
                ],
              ),
            ),
            const Divider(),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: Layout.maxContentWidth(breakpoint),
                  ),
                  child: body,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Space, a hairline, space. What separates two sections here instead of a
/// second card inside the first one.
class _SectionBreak extends StatelessWidget {
  const _SectionBreak();

  @override
  Widget build(BuildContext context) {
    return const Column(
      children: [
        SizedBox(height: AppSpace.xl),
        Divider(),
        SizedBox(height: AppSpace.xl),
      ],
    );
  }
}

/// An uppercase label over a box.
class _Field extends StatelessWidget {
  const _Field({
    required this.label,
    required this.controller,
    required this.onChanged,
    this.hint,
    this.keyboardType,
    this.inputFormatters,
  });

  final String label;
  final TextEditingController controller;
  final VoidCallback onChanged;
  final String? hint;
  final TextInputType? keyboardType;
  final List<TextInputFormatter>? inputFormatters;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        UtilityLabel(label),
        const SizedBox(height: AppSpace.xs),
        TextField(
          controller: controller,
          onChanged: (_) => onChanged(),
          style: AppType.body,
          keyboardType: keyboardType,
          inputFormatters: inputFormatters,
          decoration: InputDecoration(hintText: hint),
        ),
      ],
    );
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
    final source = edit;
    final music = context.music;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'The song', expressive: false),
        const SizedBox(height: AppSpace.xs),
        Text(
          'Clear a box to go back to what the file says.',
          style: AppType.metadata.copyWith(color: music.textSecondary),
        ),
        const SizedBox(height: AppSpace.lg),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            MusicArtwork(
              size: 96,
              shape: ArtworkShape.album,
              path: track.artworkPath,
              label: track.album,
            ),
            const SizedBox(width: AppSpace.lg),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _Field(
                    label: 'Title',
                    controller: title,
                    onChanged: onChanged,
                  ),
                  const SizedBox(height: AppSpace.md),
                  _Field(
                    label: 'Artist',
                    controller: artist,
                    onChanged: onChanged,
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.md),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _Field(
                label: 'Album',
                controller: album,
                onChanged: onChanged,
              ),
            ),
            const SizedBox(width: AppSpace.md),
            Expanded(
              child: _Field(
                label: 'Album artist',
                controller: albumArtist,
                onChanged: onChanged,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.md),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 88,
              child: _Field(
                label: 'Track',
                controller: trackNumber,
                hint: '#',
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(3),
                ],
                onChanged: onChanged,
              ),
            ),
            const SizedBox(width: AppSpace.md),
            SizedBox(
              width: 88,
              child: _Field(
                label: 'Disc',
                controller: discNumber,
                hint: '#',
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(2),
                ],
                onChanged: onChanged,
              ),
            ),
            const SizedBox(width: AppSpace.md),
            SizedBox(
              width: 110,
              child: _Field(
                label: 'Year',
                controller: year,
                hint: '1979',
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(4),
                ],
                onChanged: onChanged,
              ),
            ),
            const SizedBox(width: AppSpace.md),
            Expanded(
              child: _Field(
                label: 'Genre',
                controller: genre,
                onChanged: onChanged,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.lg),
        Row(
          children: [
            if (source == null)
              Text(
                'SHOWING THE FILE\'S OWN TAGS',
                style: AppType.utility.copyWith(color: music.textDisabled),
              )
            else
              StatusLabel(
                EditSource.label(source.source),
                tone: StatusTone.positive,
              ),
            if (onRevert != null) ...[
              const SizedBox(width: AppSpace.sm),
              TextButton(
                onPressed: onRevert,
                child: const Text('Use the file\'s tags'),
              ),
            ],
          ],
        ),
        const SizedBox(height: AppSpace.md),
        _FileFacts(track: track),
        const SizedBox(height: AppSpace.md),
        Text(
          'Corrections are kept in this app\'s own library, filed against the '
          'file\'s content hash. Nothing is written into the audio file, so '
          'the copies on your phone never have to be downloaded again.',
          style: AppType.metadata.copyWith(color: music.textSecondary),
        ),
      ],
    );
  }
}

/// The file itself, in the secondary voice.
///
/// Everything here is read-only and technical, which is exactly what the mono
/// face is for: a format, a running time, a size and the hash a correction is
/// filed under are not sentences and should not be set as if they were.
class _FileFacts extends StatelessWidget {
  const _FileFacts({required this.track});

  final Track track;

  @override
  Widget build(BuildContext context) {
    final hash = track.hash;
    final shortHash = hash.length <= 16 ? hash : '${hash.substring(0, 16)}…';

    return Wrap(
      spacing: AppSpace.xl,
      runSpacing: AppSpace.sm,
      children: [
        _Fact(label: 'Format', value: track.format.toUpperCase()),
        _Fact(label: 'Length', value: formatDuration(track.duration)),
        _Fact(label: 'Size', value: formatBytes(track.fileSize)),
        _Fact(label: 'Content hash', value: shortHash),
      ],
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        UtilityLabel(label),
        const SizedBox(height: AppSpace.xxs),
        Text(
          value,
          style: AppType.mono.copyWith(color: context.music.textSecondary),
        ),
      ],
    );
  }
}

/// The MusicBrainz half.
///
/// Every candidate is shown and none of them is applied: the search puts
/// recordings on screen, and a confirmation dialog is still between the row
/// and the library.
class _LookupSection extends StatelessWidget {
  const _LookupSection({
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
    final music = context.music;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'Look it up', expressive: false),
        const SizedBox(height: AppSpace.xs),
        Text(
          'MusicBrainz — the open music encyclopaedia. No account and no key, '
          'and nothing leaves this computer until you ask for it.',
          style: AppType.metadata.copyWith(color: music.textSecondary),
        ),
        const SizedBox(height: AppSpace.md),
        Row(
          children: [
            OutlinedButton(
              onPressed: metadata.isBusy ? null : onSearch,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (metadata.isBusy) ...[
                    const AdaptiveSpinner(size: 14),
                    const SizedBox(width: AppSpace.xs),
                  ],
                  Text(metadata.isBusy ? 'Searching…' : 'Search MusicBrainz'),
                ],
              ),
            ),
            const SizedBox(width: AppSpace.md),
            Expanded(
              child: Text(
                // Nobody credited means the sentence has no object to take —
                // "by ." reads as a bug in the app rather than as a gap in the
                // catalogue, so the clause goes rather than being padded out.
                track.artist.trim().isEmpty
                    ? 'Searches for "${track.title}".'
                    : 'Searches for "${track.title}" by ${track.artist}.',
                style: AppType.metadata.copyWith(color: music.textSecondary),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        if (searched && matches.isEmpty && !metadata.isBusy) ...[
          const SizedBox(height: AppSpace.lg),
          const SizedBox(
            height: 240,
            child: EmptyState(
              headline: 'NO\nMATCHES.',
              message: 'The title or artist here may be too far off to search '
                  'with. Correct them above and try again.',
              tone: EmptyTone.warning,
            ),
          ),
        ],
        if (matches.isNotEmpty) ...[
          const SizedBox(height: AppSpace.lg),
          Text(
            'Nothing is applied until you confirm it. The same song is often '
            'recorded more than once, and the running time is the quickest way '
            'to tell which one is yours — this one runs '
            '${formatDuration(track.duration)}.',
            style: AppType.metadata.copyWith(color: music.textSecondary),
          ),
          const SizedBox(height: AppSpace.md),
          const Divider(),
          for (final match in matches)
            _MatchRow(
              match: match,
              track: track,
              sameLength: match.length != null &&
                  (match.length! - track.duration).abs() <= _lengthTolerance,
              onApply: () => onApply(match),
            ),
        ],
      ],
    );
  }
}

/// One candidate recording, and what accepting it would change.
class _MatchRow extends StatelessWidget {
  const _MatchRow({
    required this.match,
    required this.track,
    required this.sameLength,
    required this.onApply,
  });

  final RecordingMatch match;
  final Track track;
  final bool sameLength;
  final VoidCallback onApply;

  @override
  Widget build(BuildContext context) {
    // The track and disc numbers are deliberately absent: [applyRecording]
    // leaves them alone, so listing them as changes would describe something
    // that is not going to happen.
    final changes = <Widget>[
      if (match.title != track.title)
        _ChangeLine(label: 'Title', from: track.title, to: match.title),
      if (match.artist.isNotEmpty && match.artist != track.artist)
        _ChangeLine(label: 'Artist', from: track.artist, to: match.artist),
      if (match.album != null && match.album != track.album)
        _ChangeLine(label: 'Album', from: track.album, to: match.album!),
      if (match.year != null && match.year != track.year)
        _ChangeLine(
          label: 'Year',
          from: track.year?.toString() ?? '',
          to: '${match.year}',
          mono: true,
        ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Not this song's own cover: the row describes a recording the
              // archive holds, and borrowing the artwork already on screen
              // would imply it had been matched to it.
              MusicArtwork(
                size: AppSizes.rowArtwork,
                shape: ArtworkShape.album,
                label: match.album ?? match.title,
              ),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            match.title,
                            style: AppType.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (sameLength) ...[
                          const SizedBox(width: AppSpace.sm),
                          const StatusLabel(
                            'Same length',
                            tone: StatusTone.positive,
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: AppSpace.xxs),
                    Text(
                      match.subtitle.isEmpty
                          ? match.artist
                          : '${match.artist} · ${match.subtitle}',
                      style: AppType.metadata
                          .copyWith(color: context.music.textSecondary),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: AppSpace.sm),
                    if (changes.isEmpty)
                      Text(
                        'These details already match what is on screen.',
                        style: AppType.metadata
                            .copyWith(color: context.music.textSecondary),
                      )
                    else
                      ...changes,
                  ],
                ),
              ),
              const SizedBox(width: AppSpace.md),
              TextButton(
                onPressed: onApply,
                child: const Text('Use this'),
              ),
            ],
          ),
        ),
        const Divider(),
      ],
    );
  }
}

/// `TITLE   Heroes → "Heroes"`.
///
/// The row exists so nobody has to accept a lookup to find out what it does.
class _ChangeLine extends StatelessWidget {
  const _ChangeLine({
    required this.label,
    required this.from,
    required this.to,
    this.mono = false,
  });

  final String label;
  final String from;
  final String to;

  /// Numbers, durations and formats read in the secondary voice.
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final current = mono ? AppType.monoSmall : AppType.metadata;
    // The proposed half is the loud one, so it is stated at primary rather than
    // left to inherit: `AppType.body` inherits primary already, and spelling
    // the mono variant out keeps the two branches saying the same thing.
    final proposed =
        mono ? AppType.mono.copyWith(color: music.textPrimary) : AppType.body;

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.xxs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 104, child: UtilityLabel(label)),
          const SizedBox(width: AppSpace.xs),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: from.trim().isEmpty ? 'nothing' : from,
                    style: current.copyWith(color: music.textDisabled),
                  ),
                  TextSpan(
                    text: '  →  ',
                    style:
                        AppType.metadata.copyWith(color: music.textDisabled),
                  ),
                  TextSpan(text: to, style: proposed),
                ],
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}
