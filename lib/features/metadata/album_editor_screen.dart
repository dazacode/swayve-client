import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/database/app_database.dart';
import '../../core/models/collections.dart';
import '../../core/models/track.dart';
import '../../core/models/track_edit.dart';
import '../../core/plugins/plugin_manager.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/common.dart' hide SectionHeader;
import '../../design/design.dart';
import '../../desktop/metadata/metadata_service.dart';
import '../../core/metadata/musicbrainz.dart';

/// Fixing an album's details, on the computer that owns the library.
///
/// One screen for the whole album rather than a dialog per song, because that
/// is the shape of the problem: an album arrives with the artist misspelt on
/// every track, or no year at all, and fixing that twelve times is twelve
/// chances to type it differently.
///
/// Presented as a tool rather than as a place: dense rows, uppercase field
/// labels, technical values in the mono voice, and sections separated by a
/// hairline and some space instead of by a stack of cards. Nothing here is
/// decorated, because everything here is being typed into.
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
    for (final c in [
      ..._titles.values,
      ..._artists.values,
      ..._numbers.values,
    ]) {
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
    for (final c in [
      ..._titles.values,
      ..._artists.values,
      ..._numbers.values,
    ]) {
      c.dispose();
    }
    _titles.clear();
    _artists.clear();
    _numbers.clear();

    _album.text = album.name;
    _albumArtist.text = album.artist;
    _year.text = _agreedYear(album) ?? '';
    final genres = album.tracks.map((t) => t.genre).whereType<String>().toSet();
    _genre.text = genres.length == 1 ? genres.first : '';

    for (final track in album.tracks) {
      _titles[track.id] = TextEditingController(text: track.title);
      _artists[track.id] = TextEditingController(text: track.artist);
      _numbers[track.id] = TextEditingController(
        text: track.trackNumber?.toString() ?? '',
      );
    }
    _loaded = true;
  }

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryStore>();
    final metadata = context.watch<MetadataService>();
    final album = library.albumByKey(widget.albumKey);

    if (album == null) {
      return const _EditorShell(
        title: 'Edit details',
        body: EmptyState(
          headline: 'THAT ALBUM\nIS GONE.',
          message: 'It may have been removed from the music folder.',
          tone: EmptyTone.warning,
        ),
      );
    }

    if (!_loaded) _load(album);

    final gutter = Layout.gutter(Layout.of(context));
    final sorted = [...album.tracks]..sort(compareTracksInAlbum);
    final edited = album.tracks
        .where((t) => metadata.editFor(t) != null)
        .length;

    return _EditorShell(
      title: 'Edit details',
      subtitle: album.name,
      actions: [
        FilledButton(
          onPressed: _dirty ? () => _save(album) : null,
          child: const Text('Save'),
        ),
      ],
      body: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(gutter, AppSpace.lg, gutter, 0),
            sliver: SliverList.list(
              children: [
                _AlbumFields(
                  album: _album,
                  albumArtist: _albumArtist,
                  year: _year,
                  genre: _genre,
                  albumName: album.name,
                  artworkPath: album.artworkPath,
                  trackCount: album.tracks.length,
                  editedCount: edited,
                  onChanged: _markDirty,
                  onRevert: edited == 0 ? null : () => _revert(album),
                ),
                const _SectionBreak(),
                _LookupSection(
                  album: album,
                  currentYear: _agreedYear(album),
                  matches: _matches,
                  searched: _searched,
                  onSearch: () => _search(album),
                  onApply: (match) => _apply(album, match),
                ),
                const _SectionBreak(),
                _SongsHeader(count: sorted.length),
              ],
            ),
          ),
          // Built lazily: a boxed set is a hundred rows of live text fields,
          // and a `Column` of them would build every one to show twelve.
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: gutter),
            sliver: SliverList.builder(
              itemCount: sorted.length,
              itemBuilder: (context, index) {
                final track = sorted[index];
                return _TrackRow(
                  track: track,
                  number: _numbers[track.id],
                  title: _titles[track.id],
                  artist: _artists[track.id],
                  edit: metadata.editFor(track),
                  onChanged: _markDirty,
                );
              },
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: AppSpace.xxl)),
        ],
      ),
    );
  }

  void _markDirty() {
    if (_dirty) return;
    setState(() => _dirty = true);
  }

  /// The year every song on the album agrees on, or null when they disagree.
  static String? _agreedYear(Album album) {
    final years = album.tracks.map((t) => t.year).whereType<int>().toSet();
    return years.length == 1 ? '${years.first}' : null;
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
      message:
          'Every correction on this album is discarded and the details go '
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
        message:
            'This sends the album and artist name to MusicBrainz, the '
            'open music encyclopaedia — nothing else, and nothing about you. '
            'It stays off until you turn it on, and you can turn it back off '
            'in Settings.',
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

  /// Checks the release against the audio before offering to apply it.
  ///
  /// The dialog this replaces described what *kind* of fields would change and
  /// showed not one value, because the search result it was built from carries
  /// no track listing — so the twelve titles about to land on twelve files were
  /// invisible until after they had landed. Worse, it said the songs would be
  /// "matched in playing order", which was true and was the bug: playing order
  /// comes from the track numbers, and a rip that lost its titles lost those in
  /// the same accident.
  ///
  /// Now the listing is fetched first and matched against the files' own
  /// durations, and the dialog reports what that found. A release the audio
  /// contradicts can be turned down before anything is written.
  Future<void> _apply(Album album, ReleaseMatch match) async {
    final metadata = context.read<MetadataService>();

    final aligned = await metadata.alignRelease(album, match);
    if (!mounted) return;

    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Use "${match.title}"?',
      message:
          '${aligned.summary}\n\n'
          '${aligned.isTrustworthy ? 'The album name, artist, year and cover '
                    'come from this release, and each song takes the title of the '
                    'one it was matched to.' : 'The album name, artist, year and '
                    'cover will be updated, but no song will be renamed — nothing '
                    'here lines up well enough to write over what you have.'}\n\n'
          'Nothing is written to your files, and you can revert it.',
      confirmLabel: aligned.isTrustworthy ? 'Apply' : 'Update album details',
    );
    if (!confirmed || !mounted) return;

    final outcome = await metadata.applyRelease(
      album: album,
      release: match,
      // The pairing that was just described is the one that gets written,
      // rather than a second run that could in principle answer differently.
      alignment: aligned,
    );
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

// ---------------------------------------------------------------------------
// Column geometry for the song table. Held as constants so the header labels
// and the rows underneath cannot drift apart.

const _numberWidth = 56.0;
const _lengthWidth = 64.0;
const _sourceWidth = 150.0;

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
                            style: AppType.metadata.copyWith(
                              color: context.music.textSecondary,
                            ),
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
  final TextEditingController? controller;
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
        _BareField(
          controller: controller,
          onChanged: onChanged,
          hint: hint,
          keyboardType: keyboardType,
          inputFormatters: inputFormatters,
        ),
      ],
    );
  }
}

/// The box on its own, for the song table where the column header is the label.
class _BareField extends StatelessWidget {
  const _BareField({
    required this.controller,
    required this.onChanged,
    this.hint,
    this.keyboardType,
    this.inputFormatters,
  });

  final TextEditingController? controller;
  final VoidCallback onChanged;
  final String? hint;
  final TextInputType? keyboardType;
  final List<TextInputFormatter>? inputFormatters;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      onChanged: (_) => onChanged(),
      style: AppType.body,
      keyboardType: keyboardType,
      inputFormatters: inputFormatters,
      decoration: InputDecoration(hintText: hint),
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
    required this.albumName,
    required this.artworkPath,
    required this.trackCount,
    required this.editedCount,
    required this.onChanged,
    required this.onRevert,
  });

  final TextEditingController album;
  final TextEditingController albumArtist;
  final TextEditingController year;
  final TextEditingController genre;
  final String albumName;
  final String? artworkPath;
  final int trackCount;
  final int editedCount;
  final VoidCallback onChanged;
  final VoidCallback? onRevert;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'The album', expressive: false),
        const SizedBox(height: AppSpace.xs),
        Text(
          'Applied to every song on it.',
          style: AppType.metadata.copyWith(color: music.textSecondary),
        ),
        const SizedBox(height: AppSpace.lg),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            MusicArtwork(
              size: 96,
              shape: ArtworkShape.album,
              path: artworkPath,
              label: albumName,
            ),
            const SizedBox(width: AppSpace.lg),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _Field(
                    label: 'Album',
                    controller: album,
                    onChanged: onChanged,
                  ),
                  const SizedBox(height: AppSpace.md),
                  _Field(
                    label: 'Album artist',
                    controller: albumArtist,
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
            SizedBox(
              width: 120,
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
        const SizedBox(height: AppSpace.md),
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
          style: AppType.metadata.copyWith(color: music.textSecondary),
        ),
        if (onRevert != null) ...[
          const SizedBox(height: AppSpace.xs),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: onRevert,
              child: const Text('Use the files\' tags'),
            ),
          ),
        ],
      ],
    );
  }
}

/// The MusicBrainz half.
///
/// Every candidate is shown and none of them is applied: the search puts
/// pressings on screen, and a confirmation dialog is still between the row and
/// the library.
class _LookupSection extends StatelessWidget {
  const _LookupSection({
    required this.album,
    required this.currentYear,
    required this.matches,
    required this.searched,
    required this.onSearch,
    required this.onApply,
  });

  final Album album;
  final String? currentYear;
  final List<ReleaseMatch> matches;
  final bool searched;
  final VoidCallback onSearch;
  final ValueChanged<ReleaseMatch> onApply;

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
                // A release credited to nobody leaves the sentence without an
                // object, and "by ." reads as a bug in the app rather than as a
                // gap in the catalogue.
                album.artist.trim().isEmpty
                    ? 'Searches for "${album.name}".'
                    : 'Searches for "${album.name}" by ${album.artist}.',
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
              message:
                  'The album or artist name here may be too far off to '
                  'search with. Correct them above and try again.',
              tone: EmptyTone.warning,
            ),
          ),
        ],
        if (matches.isNotEmpty) ...[
          const SizedBox(height: AppSpace.lg),
          Text(
            'Nothing is applied until you confirm it. Several pressings of the '
            'same record usually exist, and the song count is the quickest way '
            'to tell which one is yours — there '
            '${album.tracks.length == 1 ? 'is' : 'are'} '
            '${pluralize(album.tracks.length, 'song')} here.',
            style: AppType.metadata.copyWith(color: music.textSecondary),
          ),
          const SizedBox(height: AppSpace.md),
          const Divider(),
          for (final match in matches)
            _MatchRow(
              match: match,
              album: album,
              currentYear: currentYear,
              sameLength: match.trackCount == album.tracks.length,
              onApply: () => onApply(match),
            ),
        ],
      ],
    );
  }
}

/// One candidate pressing, and what accepting it would change.
class _MatchRow extends StatelessWidget {
  const _MatchRow({
    required this.match,
    required this.album,
    required this.currentYear,
    required this.sameLength,
    required this.onApply,
  });

  final ReleaseMatch match;
  final Album album;
  final String? currentYear;
  final bool sameLength;
  final VoidCallback onApply;

  @override
  Widget build(BuildContext context) {
    // Deliberately not the album's own cover: this row is a different release,
    // and borrowing the artwork already on screen would imply the archive had
    // confirmed it. The initials placeholder says "a record" without lying
    // about which one.
    final changes = <Widget>[
      if (match.title != album.name)
        _ChangeLine(label: 'Album', from: album.name, to: match.title),
      if (match.artist != album.artist)
        _ChangeLine(
          label: 'Album artist',
          from: album.artist,
          to: match.artist,
        ),
      if (match.year != null && '${match.year}' != (currentYear ?? ''))
        _ChangeLine(
          label: 'Year',
          from: currentYear ?? '',
          to: '${match.year}',
          mono: true,
        ),
      if (match.trackCount != null && match.trackCount != album.tracks.length)
        _ChangeLine(
          label: 'Songs',
          from: '${album.tracks.length}',
          to: '${match.trackCount}',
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
              MusicArtwork(
                size: AppSizes.rowArtwork,
                shape: ArtworkShape.album,
                label: match.title,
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
                      '${match.artist} · ${match.subtitle}',
                      style: AppType.metadata.copyWith(
                        color: context.music.textSecondary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: AppSpace.sm),
                    if (changes.isEmpty)
                      Text(
                        'These details already match. Applying it would still '
                        'renumber and retitle the songs from this release.',
                        style: AppType.metadata.copyWith(
                          color: context.music.textSecondary,
                        ),
                      )
                    else
                      ...changes,
                  ],
                ),
              ),
              const SizedBox(width: AppSpace.md),
              TextButton(onPressed: onApply, child: const Text('Use this')),
            ],
          ),
        ),
        const Divider(),
      ],
    );
  }
}

/// `ALBUM   Rubber Soul → Rubber Soul (2009 remaster)`.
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
    final proposed = mono
        ? AppType.mono.copyWith(color: music.textPrimary)
        : AppType.body;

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
                    style: AppType.metadata.copyWith(color: music.textDisabled),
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

/// The heading and column labels above the song table.
class _SongsHeader extends StatelessWidget {
  const _SongsHeader({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(title: 'The songs', count: count, expressive: false),
        const SizedBox(height: AppSpace.xs),
        Text(
          'Clear a box to go back to what the file says.',
          style: AppType.metadata.copyWith(color: context.music.textSecondary),
        ),
        const SizedBox(height: AppSpace.lg),
        const Row(
          children: [
            SizedBox(width: _numberWidth, child: UtilityLabel('#')),
            SizedBox(width: AppSpace.sm),
            Expanded(flex: 4, child: UtilityLabel('Title')),
            SizedBox(width: AppSpace.sm),
            Expanded(flex: 3, child: UtilityLabel('Artist')),
            SizedBox(width: AppSpace.sm),
            SizedBox(width: _lengthWidth, child: UtilityLabel('Length')),
            SizedBox(width: AppSpace.sm),
            SizedBox(width: _sourceWidth, child: UtilityLabel('Showing')),
          ],
        ),
        const SizedBox(height: AppSpace.xs),
        const Divider(),
      ],
    );
  }
}

/// One editable row per song.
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
    final source = edit;
    final music = context.music;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
          child: Row(
            children: [
              SizedBox(
                width: _numberWidth,
                child: _BareField(
                  controller: number,
                  hint: '#',
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(3),
                  ],
                  onChanged: onChanged,
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                flex: 4,
                child: _BareField(
                  controller: title,
                  hint: 'Title',
                  onChanged: onChanged,
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                flex: 3,
                child: _BareField(
                  controller: artist,
                  hint: 'Artist',
                  onChanged: onChanged,
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              SizedBox(
                width: _lengthWidth,
                child: Text(
                  formatDuration(track.duration),
                  style: AppType.monoSmall.copyWith(color: music.textSecondary),
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              SizedBox(
                width: _sourceWidth,
                child: source == null
                    ? Text(
                        'FROM FILE',
                        style: AppType.utility.copyWith(
                          color: music.textDisabled,
                        ),
                      )
                    : StatusLabel(
                        EditSource.label(
                          source.source,
                          pluginName: context.read<PluginManager>().nameFor,
                        ),
                        tone: StatusTone.positive,
                        showDot: false,
                      ),
              ),
            ],
          ),
        ),
        const Divider(),
      ],
    );
  }
}
