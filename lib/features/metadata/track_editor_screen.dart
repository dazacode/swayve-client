import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/database/app_database.dart';
import '../../core/metadata/resolver/confidence_scorer.dart';
import '../../core/metadata/resolver/metadata_candidate.dart';
import '../../core/metadata/resolver/resolved_metadata.dart';
import '../../core/metadata/resolver/sources/plugin_metadata_source.dart';
import '../../core/models/track.dart';
import '../../core/plugins/plugin_manager.dart';
import '../../core/models/track_edit.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/common.dart' hide SectionHeader;
import '../../design/design.dart';
import '../../desktop/metadata/metadata_service.dart';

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

  final _pasteUrl = TextEditingController();

  bool _loaded = false;
  bool _dirty = false;

  ResolvedMetadata? _resolved;
  bool _resolving = false;
  bool _resolvingUrl = false;
  String? _urlError;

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
    _pasteUrl.dispose();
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
            resolved: _resolved,
            resolving: _resolving,
            onFindMetadata: () => _findMetadata(track),
            onApply: (candidate) => _applyCandidate(track, candidate),
            pasteUrl: _pasteUrl,
            resolvingUrl: _resolvingUrl,
            urlError: _urlError,
            onResolveUrl: () => _resolveUrl(track),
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

  Future<void> _findMetadata(Track track) async {
    final db = context.read<AppDatabase>();
    if (!db.getBoolSetting(SettingKeys.metadataLookup)) {
      final agreed = await showAdaptiveConfirm(
        context,
        title: 'Look this song up online?',
        message: 'This sends the song, artist and album name to MusicBrainz '
            'and to any installed plugin able to look up metadata. It is the '
            'only part of this app that reaches the internet for your '
            'library on its own, it sends nothing else, and it stays off '
            'until you turn it on here.',
        confirmLabel: 'Turn on and search',
      );
      if (!agreed || !mounted) return;
      db.setBoolSetting(SettingKeys.metadataLookup, true);
    }

    setState(() => _resolving = true);
    final metadata = context.read<MetadataService>();
    final resolved = await metadata.resolve(track);
    if (!mounted) return;

    setState(() {
      _resolved = resolved;
      _resolving = false;
    });
  }

  /// Confirms and applies [candidate], from either the ranked results or the
  /// paste-a-link fallback. Returns whether it actually was applied, so a
  /// caller that only clears its own state on success — the URL box — knows
  /// whether the person backed out of the confirmation.
  Future<bool> _applyCandidate(Track track, MetadataCandidate candidate) async {
    // The album is worth spelling out. Taking it from a match can move this
    // song out of the album it currently sits with, which is a bigger change
    // than the person clicking "Apply" is likely to be picturing.
    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Use "${candidate.title}"?',
      message: 'The title, the artist'
          '${candidate.album == null ? '' : ', the album "${candidate.album}"'}'
          '${candidate.year == null ? '' : ' and the year ${candidate.year}'}'
          ' are taken from this match. The track and disc numbers are left '
          'as they are, because the same recording sits at a different '
          'position on every release it appears on. Nothing is written to '
          'your files, and you can revert it.',
      confirmLabel: 'Apply',
    );
    if (!confirmed || !mounted) return false;

    context
        .read<MetadataService>()
        .applyResolved(track: track, candidate: candidate);
    if (!mounted) return false;

    setState(() {
      _loaded = false;
      _dirty = false;
      _resolved = null;
    });
    showAppMessage(context, 'Updated. Paired phones will pick this up.');
    return true;
  }

  Future<void> _resolveUrl(Track track) async {
    final raw = _pasteUrl.text.trim();
    final uri = Uri.tryParse(raw);
    if (raw.isEmpty || uri == null || !uri.hasScheme) {
      setState(() => _urlError = "That doesn't look like a link.");
      return;
    }

    setState(() {
      _resolvingUrl = true;
      _urlError = null;
    });
    final metadata = context.read<MetadataService>();
    final resolution = await metadata.resolveUrl(uri);
    if (!mounted) return;
    setState(() => _resolvingUrl = false);

    switch (resolution) {
      case MetadataUrlFound(:final candidate):
        final applied = await _applyCandidate(track, candidate);
        if (applied) _pasteUrl.clear();
      case MetadataUrlEmpty():
        setState(() {
          _urlError =
              'That link was recognised, but nothing was found for it.';
        });
      case MetadataUrlNeedsPlugin(:final pluginName):
        setState(() => _urlError = 'This link requires the $pluginName plugin.');
      case MetadataUrlNotRecognized():
        setState(() => _urlError = 'No installed source recognises that link.');
    }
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
                EditSource.label(
                  source.source,
                  pluginName: context.read<PluginManager>().nameFor,
                ),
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

/// What a person calls a resolver source id — `local`, `musicbrainz`, or a
/// plugin id resolved through [PluginManager.nameFor].
String sourceDisplayName(String sourceId, PluginManager plugins) => switch (sourceId) {
      'local' => 'Local library',
      'musicbrainz' => 'MusicBrainz',
      final pluginId => plugins.nameFor(pluginId),
    };

/// Every metadata source at once — the local library, MusicBrainz, and
/// every running plugin able to search its own catalogue — plus a
/// paste-a-link fallback for whatever none of them found by name.
///
/// Every candidate is shown and none of them is applied: resolving puts
/// candidates on screen, and a confirmation dialog is still between a row
/// and the library. See [MetadataService.resolve].
class _LookupSection extends StatelessWidget {
  const _LookupSection({
    required this.track,
    required this.resolved,
    required this.resolving,
    required this.onFindMetadata,
    required this.onApply,
    required this.pasteUrl,
    required this.resolvingUrl,
    required this.urlError,
    required this.onResolveUrl,
  });

  final Track track;
  final ResolvedMetadata? resolved;
  final bool resolving;
  final VoidCallback onFindMetadata;
  final ValueChanged<MetadataCandidate> onApply;
  final TextEditingController pasteUrl;
  final bool resolvingUrl;
  final String? urlError;
  final VoidCallback onResolveUrl;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final result = resolved;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'Find metadata', expressive: false),
        const SizedBox(height: AppSpace.xs),
        Text(
          'MusicBrainz, this library, and any installed plugin able to look '
          'up a song — all asked at once. No account and no key, and nothing '
          'leaves this computer until you ask for it.',
          style: AppType.metadata.copyWith(color: music.textSecondary),
        ),
        const SizedBox(height: AppSpace.md),
        Row(
          children: [
            OutlinedButton(
              onPressed: resolving ? null : onFindMetadata,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (resolving) ...[
                    const AdaptiveSpinner(size: 14),
                    const SizedBox(width: AppSpace.xs),
                  ],
                  Text(resolving ? 'Searching…' : 'Find metadata'),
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
        if (result != null) ...[
          const SizedBox(height: AppSpace.md),
          _SourceOutcomeRow(sourceOutcomes: result.sourceOutcomes),
        ],
        if (result != null && result.isEmpty) ...[
          const SizedBox(height: AppSpace.lg),
          const SizedBox(
            height: 240,
            child: EmptyState(
              headline: 'NO\nMATCHES.',
              message: 'No source recognised this one. Correct the title or '
                  'artist above and try again, or paste a link below.',
              tone: EmptyTone.warning,
            ),
          ),
        ],
        if (result != null && result.candidates.isNotEmpty) ...[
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
          for (final scored in result.candidates)
            _CandidateRow(
              scored: scored,
              track: track,
              onApply: () => onApply(scored.candidate),
            ),
        ],
        const _SectionBreak(),
        _PasteLinkSection(
          controller: pasteUrl,
          resolving: resolvingUrl,
          error: urlError,
          onResolve: onResolveUrl,
        ),
      ],
    );
  }
}

/// What each source did with the last query — the §18 progress line: "✓
/// Local library, ✓ MusicBrainz, ✗ SoundCloud — could not be reached."
class _SourceOutcomeRow extends StatelessWidget {
  const _SourceOutcomeRow({required this.sourceOutcomes});

  final Map<String, SourceOutcome> sourceOutcomes;

  @override
  Widget build(BuildContext context) {
    if (sourceOutcomes.isEmpty) return const SizedBox.shrink();
    final music = context.music;
    final plugins = context.watch<PluginManager>();

    return Wrap(
      spacing: AppSpace.md,
      runSpacing: AppSpace.xs,
      children: [
        for (final entry in sourceOutcomes.entries)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                switch (entry.value) {
                  SourceAnswered() => Icons.check_circle_outline,
                  SourceNoMatch() => Icons.remove_circle_outline,
                  SourceFailed() => Icons.error_outline,
                },
                size: 14,
                color: switch (entry.value) {
                  SourceAnswered() => music.positive,
                  SourceNoMatch() => music.textDisabled,
                  SourceFailed() => music.negative,
                },
              ),
              const SizedBox(width: AppSpace.xxs),
              Text(
                switch (entry.value) {
                  SourceAnswered(:final matchCount) =>
                    '${sourceDisplayName(entry.key, plugins)} · $matchCount',
                  SourceNoMatch() => sourceDisplayName(entry.key, plugins),
                  SourceFailed(:final reason) =>
                    '${sourceDisplayName(entry.key, plugins)} — $reason',
                },
                style: AppType.metadata.copyWith(color: music.textSecondary),
              ),
            ],
          ),
      ],
    );
  }
}

/// One candidate, and what accepting it would change.
class _CandidateRow extends StatelessWidget {
  const _CandidateRow({
    required this.scored,
    required this.track,
    required this.onApply,
  });

  final ScoredCandidate scored;
  final Track track;
  final VoidCallback onApply;

  static const _tierTone = {
    MatchTier.strong: StatusTone.positive,
    MatchTier.likely: StatusTone.positive,
    MatchTier.possible: StatusTone.caution,
    MatchTier.weak: StatusTone.neutral,
  };

  static const _tierLabel = {
    MatchTier.strong: 'Strong match',
    MatchTier.likely: 'Likely match',
    MatchTier.possible: 'Possible match',
    MatchTier.weak: 'Weak match',
  };

  @override
  Widget build(BuildContext context) {
    final candidate = scored.candidate;
    // The track and disc numbers are deliberately absent: [applyResolved]
    // leaves them alone, so listing them as changes would describe something
    // that is not going to happen.
    final changes = <Widget>[
      if (candidate.title != track.title)
        _ChangeLine(label: 'Title', from: track.title, to: candidate.title),
      if (candidate.primaryArtist.isNotEmpty &&
          candidate.primaryArtist != track.artist)
        _ChangeLine(
          label: 'Artist',
          from: track.artist,
          to: candidate.artists.join(', '),
        ),
      if (candidate.album != null && candidate.album != track.album)
        _ChangeLine(label: 'Album', from: track.album, to: candidate.album!),
      if (candidate.year != null && candidate.year != track.year)
        _ChangeLine(
          label: 'Year',
          from: track.year?.toString() ?? '',
          to: '${candidate.year}',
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
              // Not this song's own cover: the row describes something a
              // source holds, and borrowing the artwork already on screen
              // would imply it had been matched to it.
              MusicArtwork(
                size: AppSizes.rowArtwork,
                shape: ArtworkShape.album,
                label: candidate.album ?? candidate.title,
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
                            candidate.title,
                            style: AppType.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: AppSpace.sm),
                        StatusLabel(
                          '${_tierLabel[scored.tier]} · ${scored.confidence}%',
                          tone: _tierTone[scored.tier]!,
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpace.xxs),
                    Text(
                      sourceDisplayName(
                        candidate.sourceId,
                        context.watch<PluginManager>(),
                      ),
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

/// "Can't find your track? Paste a link" — spec §15.
class _PasteLinkSection extends StatelessWidget {
  const _PasteLinkSection({
    required this.controller,
    required this.resolving,
    required this.error,
    required this.onResolve,
  });

  final TextEditingController controller;
  final bool resolving;
  final String? error;
  final VoidCallback onResolve;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          "Can't find your track?",
          style: AppType.body.copyWith(color: music.textPrimary),
        ),
        const SizedBox(height: AppSpace.xxs),
        Text(
          'Paste a link from one of your installed sources.',
          style: AppType.metadata.copyWith(color: music.textSecondary),
        ),
        const SizedBox(height: AppSpace.sm),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                controller: controller,
                decoration: const InputDecoration(
                  hintText: 'https://…',
                  isDense: true,
                ),
                onSubmitted: (_) => resolving ? null : onResolve(),
              ),
            ),
            const SizedBox(width: AppSpace.md),
            OutlinedButton(
              onPressed: resolving ? null : onResolve,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (resolving) ...[
                    const AdaptiveSpinner(size: 14),
                    const SizedBox(width: AppSpace.xs),
                  ],
                  Text(resolving ? 'Resolving…' : 'Identify track'),
                ],
              ),
            ),
          ],
        ),
        if (error != null) ...[
          const SizedBox(height: AppSpace.xs),
          Text(
            error!,
            style: AppType.metadata.copyWith(color: music.negative),
          ),
        ],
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
