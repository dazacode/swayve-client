import 'package:material_ui/material_ui.dart';

import '../../core/audio/audio_quality.dart';
import '../../core/models/collections.dart';
import '../../core/models/track.dart';
import '../design.dart';

/// A development-only catalogue of the design system.
///
/// Two jobs. The obvious one is that the visual language can be audited in one
/// scroll instead of by navigating the whole application. The less obvious one
/// matters more: every component is shown here against the cases that actually
/// break layouts — a 90-character song title, a Japanese album, an artist with
/// no photograph, a track with no metadata at all. A component that survives
/// this screen survives a real library.
///
/// Not reachable from the shipped interface. Launch it with:
///
/// ```
/// flutter run -d windows --dart-define=MUSICSYNC_GALLERY=true
/// ```
///
/// The value has to be the literal `true`. `bool.fromEnvironment` only accepts
/// `true` or `false`, and silently answers `false` for anything else — so
/// `=1` builds the ordinary app and looks like the flag was ignored.
///
/// The sample data below is the one place in the project where fabricated
/// titles are correct (§58): these are fixtures for isolated components, not
/// placeholder content standing in for a real library.
class ComponentGallery extends StatelessWidget {
  const ComponentGallery({super.key});

  /// Set by `--dart-define=MUSICSYNC_GALLERY=1`.
  static const bool enabled = bool.fromEnvironment(
    'MUSICSYNC_GALLERY',
    defaultValue: false,
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.music.canvas,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(AppSpace.lg),
          children: const [
            _Title('Graphic Player'),
            SizedBox(height: AppSpace.xl),
            _TypeSection(),
            _ColorSection(),
            _ShapeSection(),
            _ArtworkSection(),
            _LabelSection(),
            _TransportSection(),
            _TrackRowSection(),
            _TileSection(),
            _PosterSection(),
            _EnvironmentSection(),
            _GlassSection(),
            _MiniPlayerMockSection(),
            _EmptySection(),
            SizedBox(height: AppSpace.xxxl),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- fixtures

/// A track with everything present.
Track _track({
  String title = 'Squabble Up',
  String artist = 'Kendrick Lamar',
  String album = 'GNX',
  SyncState state = SyncState.downloaded,
  AudioSpec spec = const AudioSpec(
    codec: AudioCodec.flac,
    sampleRate: 96000,
    bitDepth: 24,
  ),
  int? number,
}) {
  final now = DateTime(2026, 1, 1);
  return Track(
    id: '$title-$artist',
    hash: 'fixture',
    title: title,
    artist: artist,
    albumArtist: artist,
    album: album,
    duration: const Duration(minutes: 2, seconds: 37),
    format: 'flac',
    fileSize: 41 * 1024 * 1024,
    dateAdded: now,
    lastModified: now,
    trackNumber: number,
    syncState: state,
    spec: spec,
  );
}

// ------------------------------------------------------------------ sections

/// Typography, grouped by where drama is earned rather than stacked as one
/// undifferentiated scale.
///
/// The two hero/display lines used to sit directly above the functional
/// roles with nothing marking the line between them — accurate to how the
/// type ramp is built, misleading about how it is *used*. Hero and display
/// belong to a handful of editorial moments (Home's greeting, an artist's
/// name at the top of their page); the other seven roles are what the rest
/// of the application — every button, row and label — actually looks like.
/// Splitting the two groups here is what stops a future screen reaching for
/// hero scale because the gallery showed it first.
class _TypeSection extends StatelessWidget {
  const _TypeSection();

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    return _Section(
      'Typography',
      'Geist. Drama is earned, not default — most of the app is the second '
          'group below.',
      [
        Text(
          'EDITORIAL MOMENTS — RARE',
          style: AppType.utility.copyWith(color: context.music.textDisabled),
        ),
        const SizedBox(height: AppSpace.sm),
        Text('YOUR\nLIBRARY', style: AppType.heroFor(width)),
        const SizedBox(height: AppSpace.xxs),
        Text(
          'Hero — a page that is a poster: a greeting, a record\'s own title',
          style: AppType.caption.copyWith(color: context.music.textDisabled),
        ),
        const SizedBox(height: AppSpace.md),
        Text('Kendrick Lamar', style: AppType.displayFor(width)),
        const SizedBox(height: AppSpace.xxs),
        Text(
          'Display — an artist or an album, once per page, at the top',
          style: AppType.caption.copyWith(color: context.music.textDisabled),
        ),
        const SizedBox(height: AppSpace.xl),
        Text(
          'FUNCTIONAL UI — MOST OF THE APP',
          style: AppType.utility.copyWith(color: context.music.textDisabled),
        ),
        const SizedBox(height: AppSpace.sm),
        _TypeRow('Heading', 'Major page titles', AppType.heading),
        _TypeRow('Section', 'Grouping a run of content', AppType.section),
        _TypeRow(
          'Title',
          'A track, an album, an artist in a row',
          AppType.title,
        ),
        _TypeRow('Body', 'Running text and control labels', AppType.body),
        _TypeRow(
          'Metadata',
          'Secondary information — the second line of a row',
          AppType.metadata.copyWith(color: context.music.textSecondary),
        ),
        _TypeRow(
          'Caption',
          'Supporting text only, never the only thing on a row',
          AppType.caption.copyWith(color: context.music.textDisabled),
        ),
        const SizedBox(height: AppSpace.xs),
        const UtilityLabel('Utility label', trailing: '12'),
        const SizedBox(height: AppSpace.xs),
        Text(
          'FLAC / 24-BIT / 96 KHZ',
          style: AppType.mono.copyWith(color: context.music.textSecondary),
        ),
        const SizedBox(height: AppSpace.xxs),
        Text(
          'Utility / mono — supporting technical information',
          style: AppType.caption.copyWith(color: context.music.textDisabled),
        ),
      ],
    );
  }
}

/// One functional type role, shown with what it is actually for.
class _TypeRow extends StatelessWidget {
  const _TypeRow(this.label, this.usage, this.style);

  final String label;
  final String usage;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text('$label — ', style: style),
          Expanded(
            child: Text(
              usage,
              style: AppType.caption.copyWith(
                color: context.music.textDisabled,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Colour, shown as the four systems it actually is rather than as one flat
/// swatch grid.
///
/// The grid this replaced said "one accent" and showed Signal Blue, which is
/// true of exactly one state — nothing playing — and reads as the whole
/// system to anyone who has not also read `MusicTheme`'s own doc comment.
/// This section exists so that reading is optional: the idle accent and an
/// artwork accent sit side by side, so the transition between them is
/// something you can see rather than something you have to be told about.
class _ColorSection extends StatelessWidget {
  const _ColorSection();

  /// Seeds chosen to spread `AccentPalette`'s walk across its real range
  /// rather than to look pretty: a saturated warm hue, a cool one, a dark
  /// jewel tone, a bright one near the lightness ceiling, and a
  /// near-greyscale cover that falls all the way back to the brand accent —
  /// see `AccentPalette.from`'s own `_minSaturation` guard.
  static const _artworkSeeds = <(String, double, double, double)>[
    ('Warm', 18, 0.7, 0.45),
    ('Cool', 205, 0.6, 0.4),
    ('Dark jewel', 265, 0.55, 0.22),
    ('Bright', 95, 0.5, 0.62),
    ('Low-saturation', 40, 0.05, 0.5),
  ];

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final ground = Theme.of(context).brightness == Brightness.dark
        ? GroundPalette.dark
        : GroundPalette.light;

    return _Section(
      'Colour',
      'One contextual accent. Signal Blue at rest; artwork-derived while '
          'music is active.',
      [
        _SwatchGroup('Neutral — the stable foundation', [
          _Swatch('canvas', music.canvas),
          _Swatch('surface', music.surface),
          _Swatch('surfaceRaised', music.surfaceRaised),
          _Swatch('divider', music.divider),
        ]),
        _SwatchGroup(
          'Brand — the idle accent',
          [
            _Swatch('accent (idle)', music.accent),
            _Swatch('accentHover', music.accentHover),
            _Swatch('accentPressed', music.accentPressed),
          ],
          note:
              'What the interface wears when nothing is playing, the '
              'record is monochrome, or the artwork accent is off. The '
              'dynamic accent borrows this slot; it does not replace it.',
        ),
        _SwatchGroup(
          'Artwork accent — while music is active',
          [
            for (final (label, hue, sat, light) in _artworkSeeds)
              _Swatch(
                label,
                AccentPalette.from(
                  HSLColor.fromAHSL(1, hue, sat, light).toColor(),
                  ground: ground,
                ).base,
              ),
          ],
          note:
              'Taken from `AccentPalette.from(seed)` — the same call that '
              'colours the mini player and the shelf card for the same '
              'record, walked for contrast on this ground.',
        ),
        _SwatchGroup(
          'Poster environment — immersive artwork surfaces',
          [
            for (final (label, hue, sat, light) in _artworkSeeds.take(3))
              _Swatch(
                label,
                PosterPalette.fromTint(
                  HSLColor.fromAHSL(1, hue, sat, light).toColor(),
                ).field,
              ),
          ],
          note:
              'Generated through `PosterPalette` for Now Playing, an '
              'album, an artist — full-bleed fields the mark colour above '
              'never has to be. See "Poster environment" below for how deep '
              'it goes on Now Playing specifically.',
        ),
        _SwatchGroup(
          'Semantic — independent of artwork',
          [
            _Swatch('positive', music.positive),
            _Swatch('caution', music.caution),
            _Swatch('negative', music.negative),
          ],
          note:
              'Synced, on-device, offline, failed. Never borrowed for '
              'decoration, and never replaced by whatever the record is '
              'wearing.',
        ),
      ],
    );
  }
}

/// A labelled cluster of swatches — one row per colour system, so the
/// section reads as "here are the four systems" rather than as one
/// undifferentiated grid a caption has to explain from outside it.
class _SwatchGroup extends StatelessWidget {
  const _SwatchGroup(this.label, this.swatches, {this.note});

  final String label;
  final List<Widget> swatches;
  final String? note;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: AppType.control.copyWith(color: context.music.textPrimary),
          ),
          const SizedBox(height: AppSpace.xs),
          Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.sm,
            children: swatches,
          ),
          if (note != null) ...[
            const SizedBox(height: AppSpace.xs),
            SizedBox(
              width: 420,
              child: Text(
                note!,
                style: AppType.caption.copyWith(
                  color: context.music.textDisabled,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ShapeSection extends StatelessWidget {
  const _ShapeSection();

  @override
  Widget build(BuildContext context) {
    return _Section(
      'Shape language',
      'Square is an album, a circle is a person, a soft square is a collection.',
      [
        Row(
          children: const [
            _ShapeDemo('Album', ArtworkShape.album),
            SizedBox(width: AppSpace.lg),
            _ShapeDemo('Artist', ArtworkShape.artist),
            SizedBox(width: AppSpace.lg),
            _ShapeDemo('Collection', ArtworkShape.collection),
          ],
        ),
      ],
    );
  }
}

class _ArtworkSection extends StatelessWidget {
  const _ArtworkSection();

  @override
  Widget build(BuildContext context) {
    return _Section(
      'Artwork placeholders',
      'Missing covers are flat and lettered, so a shelf of untagged files is '
          'still navigable. Nothing here is a gradient.',
      [
        Wrap(
          spacing: AppSpace.md,
          runSpacing: AppSpace.md,
          children: const [
            MusicArtwork(size: 44, shape: ArtworkShape.album, label: 'GNX'),
            MusicArtwork(
              size: 72,
              shape: ArtworkShape.album,
              label: 'To Pimp A Butterfly',
            ),
            MusicArtwork(
              size: 72,
              shape: ArtworkShape.artist,
              label: 'Kendrick Lamar',
            ),
            MusicArtwork(
              size: 72,
              shape: ArtworkShape.collection,
              label: 'Recently Added',
            ),
            // No letters to take: this is the glyph fallback.
            MusicArtwork(size: 72, shape: ArtworkShape.album, label: '君の名は'),
            MusicArtwork(size: 72, shape: ArtworkShape.album),
            ArtworkSkeleton(size: 72, shape: ArtworkShape.album),
          ],
        ),
      ],
    );
  }
}

class _LabelSection extends StatelessWidget {
  const _LabelSection();

  @override
  Widget build(BuildContext context) {
    return _Section(
      'Status and quality',
      'Never colour alone — every state carries a word.',
      [
        Wrap(
          spacing: AppSpace.md,
          runSpacing: AppSpace.sm,
          children: const [
            StatusLabel(Availability.onDevice, tone: StatusTone.positive),
            StatusLabel(Availability.streaming, tone: StatusTone.active),
            StatusLabel(Availability.syncing, tone: StatusTone.active),
            StatusLabel(Availability.offline, tone: StatusTone.caution),
            StatusLabel(Availability.failed, tone: StatusTone.negative),
          ],
        ),
        const SizedBox(height: AppSpace.md),
        Wrap(
          spacing: AppSpace.sm,
          runSpacing: AppSpace.sm,
          children: const [
            QualityBadge(
              AudioSpec(
                codec: AudioCodec.flac,
                sampleRate: 96000,
                bitDepth: 24,
              ),
            ),
            QualityBadge(
              AudioSpec(
                codec: AudioCodec.flac,
                sampleRate: 44100,
                bitDepth: 16,
              ),
            ),
            QualityBadge(AudioSpec(codec: AudioCodec.aac, bitrate: 256000)),
            QualityBadge(AudioSpec(codec: AudioCodec.mp3, bitrate: 128000)),
            QualityBadge(
              AudioSpec(
                codec: AudioCodec.flac,
                sampleRate: 96000,
                bitDepth: 24,
              ),
              detail: QualityDetail.full,
            ),
            QualityBadge(
              AudioSpec(
                codec: AudioCodec.mp3,
                bitrate: 320000,
                sampleRate: 44100,
              ),
              detail: QualityDetail.full,
            ),
            // Unknown collapses to nothing rather than drawing an empty outline.
            QualityBadge(AudioSpec.unknown),
          ],
        ),
      ],
    );
  }
}

class _TransportSection extends StatefulWidget {
  const _TransportSection();

  @override
  State<_TransportSection> createState() => _TransportSectionState();
}

class _TransportSectionState extends State<_TransportSection> {
  bool _playing = false;
  bool _shuffle = false;

  @override
  Widget build(BuildContext context) {
    return _Section(
      'Transport',
      'Play is the only filled circle in the product — at 64, 48 and 32 it is '
          'recognisably the same object.',
      [
        Row(
          children: [
            TransportButton(
              icon: Icons.shuffle_rounded,
              semanticLabel: 'Shuffle',
              active: _shuffle,
              badge: true,
              onPressed: () => setState(() => _shuffle = !_shuffle),
            ),
            const SizedBox(width: AppSpace.sm),
            TransportButton(
              icon: Icons.skip_previous_rounded,
              semanticLabel: 'Previous',
              onPressed: () {},
            ),
            const SizedBox(width: AppSpace.sm),
            PlayButton(
              isPlaying: _playing,
              onPressed: () => setState(() => _playing = !_playing),
            ),
            const SizedBox(width: AppSpace.sm),
            TransportButton(
              icon: Icons.skip_next_rounded,
              semanticLabel: 'Next',
              onPressed: () {},
            ),
            const SizedBox(width: AppSpace.sm),
            // Disabled, to check the whole row still reads at a glance.
            const TransportButton(
              icon: Icons.repeat_rounded,
              semanticLabel: 'Repeat',
              onPressed: null,
            ),
          ],
        ),
        const SizedBox(height: AppSpace.md),
        Row(
          children: [
            PlayButton(
              isPlaying: false,
              onPressed: () {},
              size: PlayButton.medium,
            ),
            const SizedBox(width: AppSpace.md),
            PlayButton(
              isPlaying: true,
              onPressed: () {},
              size: PlayButton.small,
            ),
            const SizedBox(width: AppSpace.md),
            const PlayButton(
              isPlaying: false,
              onPressed: null,
              size: PlayButton.small,
            ),
            const SizedBox(width: AppSpace.md),
            PlayButton(
              isPlaying: false,
              onPressed: () {},
              size: PlayButton.small,
              loading: true,
            ),
          ],
        ),
        const SizedBox(height: AppSpace.lg),
        const ProgressLine(value: 0.42),
        const SizedBox(height: AppSpace.sm),
        const ProgressLine(value: null),
      ],
    );
  }
}

class _TrackRowSection extends StatelessWidget {
  const _TrackRowSection();

  @override
  Widget build(BuildContext context) {
    return _Section(
      'Track rows',
      'The current track is marked twice — accent type and a moving glyph. '
          'Album lists drop the artwork.',
      [
        MusicTrackRow(track: _track(), onTap: () {}, onMore: () {}),
        MusicTrackRow(
          track: _track(title: 'Luther', artist: 'Kendrick Lamar, SZA'),
          isCurrent: true,
          isPlaying: true,
          onTap: () {},
          onMore: () {},
        ),
        MusicTrackRow(
          track: _track(title: 'Man At The Garden'),
          isCurrent: true,
          isPlaying: false,
          onTap: () {},
        ),
        const SizedBox(height: AppSpace.md),
        // Three shapes, never three colours. The half-filled one is what an
        // album with some of its songs liked wears, and pressing it fills the
        // rest in rather than clearing what is there.
        const UtilityLabel('The heart', trailing: 'shape carries the state'),
        const SizedBox(height: AppSpace.xs),
        Row(
          children: [
            for (final state in LikeState.values) ...[
              LikeButton(
                state: state,
                semanticLabel: 'Like',
                iconSize: 22,
                target: AppSizes.minTouchTarget,
                onPressed: () {},
              ),
              const SizedBox(width: AppSpace.xs),
              Text(state.name, style: AppType.metadata),
              const SizedBox(width: AppSpace.lg),
            ],
          ],
        ),
        const SizedBox(height: AppSpace.md),
        const UtilityLabel('Liked', trailing: 'always drawn'),
        const SizedBox(height: AppSpace.xs),
        MusicTrackRow(
          track: _track(title: 'Reincarnated'),
          liked: true,
          onToggleLike: () {},
          onTap: () {},
          onMore: () {},
        ),
        MusicTrackRow(
          track: _track(title: 'TV Off'),
          onToggleLike: () {},
          onTap: () {},
          onMore: () {},
        ),
        const SizedBox(height: AppSpace.md),
        const UtilityLabel('In an album', trailing: 'no artwork'),
        const SizedBox(height: AppSpace.xs),
        MusicTrackRow(
          track: _track(title: 'wacced out murals', number: 1),
          showArtwork: false,
          index: 1,
          onTap: () {},
          onMore: () {},
        ),
        MusicTrackRow(
          track: _track(title: 'squabble up', number: 2),
          showArtwork: false,
          index: 2,
          onTap: () {},
          onMore: () {},
        ),
        const SizedBox(height: AppSpace.md),
        const UtilityLabel('Edge cases'),
        const SizedBox(height: AppSpace.xs),
        MusicTrackRow(
          track: _track(title: 'DNA.'),
          onTap: () {},
        ),
        MusicTrackRow(
          track: _track(
            title:
                'A Very Long Song Title That Would Normally Destroy A Layout '
                'That Had Not Been Thought About Properly',
            artist:
                'An Artist With A Similarly Unreasonable Name, '
                'And A Second One, And A Third',
          ),
          onTap: () {},
          onMore: () {},
        ),
        MusicTrackRow(
          track: _track(title: '前前前世', artist: 'RADWIMPS', album: '君の名は。'),
          onTap: () {},
        ),
        MusicTrackRow(
          track: _track(title: '어떻게 이별까지 사랑하겠어', artist: 'AKMU'),
          onTap: () {},
        ),
        MusicTrackRow(
          track: _track(title: 'Unknown', artist: '', album: ''),
          onTap: () {},
        ),
      ],
    );
  }
}

class _TileSection extends StatelessWidget {
  const _TileSection();

  @override
  Widget build(BuildContext context) {
    final now = DateTime(2026, 1, 1);
    final album = Album(
      key: 'gnx',
      name: 'GNX',
      artist: 'Kendrick Lamar',
      tracks: [
        _track(number: 1),
        _track(title: 'luther', number: 2),
      ],
    );
    final longAlbum = Album(
      key: 'long',
      name: 'An Album Title That Runs On Well Past The Width Of Its Own Tile',
      artist: 'A Correspondingly Long Artist Name',
      tracks: [_track()],
    );
    final artist = Artist(
      key: 'kendrick lamar',
      taggedName: 'Kendrick Lamar',
      tracks: [
        _track(),
        _track(title: 'luther'),
      ],
    );

    // Referenced so the fixture timestamp is obviously deliberate rather than
    // an unused local if the fixtures are edited later.
    assert(now.year == 2026);

    return _Section(
      'Tiles and shelves',
      'Artwork is the content; the label under it is a caption. No cards.',
      [
        SizedBox(
          height: 220,
          child: MediaShelf(
            itemCount: 6,
            padding: EdgeInsets.zero,
            itemBuilder: (context, index, width) => index.isEven
                ? AlbumTile(
                    album: album,
                    onTap: () {},
                    onPlay: () {},
                    width: width,
                    // The heart lives beside the caption, on the canvas, never
                    // over the cover: the artwork is the content, and furniture
                    // on top of it is the first step towards a tile that is
                    // mostly chrome.
                    like: LikeButton(
                      state: LikeState.all,
                      semanticLabel: 'Like the album',
                      onPressed: () {},
                    ),
                  )
                : AlbumTile(
                    album: longAlbum,
                    onTap: () {},
                    onPlay: () {},
                    width: width,
                    like: LikeButton(
                      state: LikeState.some,
                      semanticLabel: 'Like the album',
                      onPressed: () {},
                    ),
                  ),
          ),
        ),
        const SizedBox(height: AppSpace.lg),
        SizedBox(
          height: 220,
          child: MediaShelf(
            itemCount: 5,
            padding: EdgeInsets.zero,
            centeredLabels: true,
            itemBuilder: (context, index, width) =>
                ArtistTile(artist: artist, onTap: () {}, width: width),
          ),
        ),
      ],
    );
  }
}

/// The editorial register.
///
/// The fields below are built from tints the way real ones are — the same
/// `PosterPalette.fromTint` a record goes through — so what is on screen here
/// is what a sleeve of that colour would actually produce, including which ink
/// it gets handed. The violet is worth looking at specifically: it sits in the
/// band where neither black nor white clears AA, and the palette walks it out
/// of that band rather than shipping an unreadable page.
class _PosterSection extends StatelessWidget {
  const _PosterSection();

  static const _hues = <double>[8, 55, 105, 210, 280, 340];

  @override
  Widget build(BuildContext context) {
    return _Section(
      'Poster mode',
      'The record art-directs the page. Every one of these is one flat field '
          'with its ink chosen by contrast — no gradient, no scrim, no blur.',
      [
        Wrap(
          spacing: AppSpace.sm,
          runSpacing: AppSpace.sm,
          children: [
            for (final hue in _hues)
              SizedBox(
                width: 150,
                height: 150,
                child: PosterField(
                  // These swatches are the catalogue's own worked example of a
                  // *bounded* poster — a 150pt square with page on all four
                  // sides — so they take the hairline every bounded field
                  // takes. Without it the light ground's yellows and cyans meet
                  // the page at about 1.3:1 and the swatch grid stops having
                  // edges, which is a poor advertisement for a component whose
                  // whole subject is colour.
                  bounded: true,
                  fallback: PosterPalette.fromTint(
                    HSLColor.fromAHSL(1, hue, 0.5, 0.3).toColor(),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpace.sm),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Builder(
                          builder: (context) => UtilityLabel(
                            'Hue',
                            trailing: hue.round().toString(),
                            color: PosterSurface.inkOf(context),
                          ),
                        ),
                        const Text('Go Ghost', style: AppType.heading),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: AppSpace.lg),
        const UtilityLabel('Type may leave the page'),
        const SizedBox(height: AppSpace.xs),
        const SizedBox(height: 90, child: BleedHeadline('KENDRICK LAMAR')),
      ],
    );
  }
}

class _EnvironmentSection extends StatelessWidget {
  const _EnvironmentSection();

  /// A saturated warm hue, a pale one, and a near-neutral one — the three
  /// worst cases for the scrim's legibility contract: a strong colour that
  /// has to read as atmosphere without becoming a wash, a pale field where
  /// the top-of-screen gradient stops must not read as a colour shift, and a
  /// case with almost nothing for the blur to say.
  static const _swatches = <(String, double, double)>[
    ('Saturated red', 8, 0.55),
    ('Pale yellow', 55, 0.88),
    ('Near-greyscale', 0, 0.04),
  ];

  @override
  Widget build(BuildContext context) {
    const size = Size(220, 400);
    return _Section(
      'Poster environment',
      'The most immersive of the artwork-driven surfaces (see "Colour" '
          'above). Now Playing only, for now. The same field poster mode '
          'uses, but with a blurred backdrop and a gradient scrim fading '
          'down into it — fixture swatches have no artwork file, so only '
          'the scrim and field are exercised here, not the blur layer. '
          'Everything below the scrim line sits on the flat field poster '
          'mode already proves legible.',
      [
        Wrap(
          spacing: AppSpace.sm,
          runSpacing: AppSpace.sm,
          children: [
            for (final (label, hue, saturation) in _swatches)
              SizedBox.fromSize(
                size: size,
                child: ClipRRect(
                  borderRadius: AppRadii.allMedium,
                  child: MediaQuery(
                    // `PosterEnvironment` sizes its backdrop from the ambient
                    // screen, because it is built to be the whole screen on
                    // Now Playing. Overriding the size here is what lets a
                    // gallery swatch preview it at a fraction of that.
                    data: MediaQuery.of(context).copyWith(size: size),
                    child: PosterEnvironment(
                      fallback: PosterPalette.fromTint(
                        HSLColor.fromAHSL(1, hue, saturation, 0.3).toColor(),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(AppSpace.md),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Builder(
                              builder: (context) => UtilityLabel(
                                label,
                                color: PosterSurface.inkOf(context),
                              ),
                            ),
                            const Text('Go Ghost', style: AppType.heading),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// [GlassSurface]'s three tiers, over a backdrop with something behind it to
/// blur — a flat swatch tells you nothing about a material whose entire
/// point is what it does to what's underneath.
///
/// This machine renders the honest, platform-conditional answer: on
/// Cupertino it's frosted blur or Liquid Glass depending on
/// `AppPlatform.usesLiquidGlass`; everywhere else `GlassSurface` is
/// deliberately an opaque fill with no blur pass, because blurred chrome is
/// an Apple idiom (see the tab bar's own note). That is not a gap in this
/// screenshot — it's the component working as designed on this platform.
class _GlassSection extends StatelessWidget {
  const _GlassSection();

  @override
  Widget build(BuildContext context) {
    return _Section(
      'Glass surfaces',
      'Translucent chrome for controls, menus and sheets — never for '
          'ordinary cards. Renders as opaque fill outside Cupertino; see the '
          'note in `GlassSurface` for why.',
      [
        SizedBox(
          height: 160,
          child: Stack(
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        HSLColor.fromAHSL(1, 18, 0.65, 0.42).toColor(),
                        HSLColor.fromAHSL(1, 265, 0.55, 0.3).toColor(),
                      ],
                    ),
                    borderRadius: AppRadii.allMedium,
                  ),
                ),
              ),
              Positioned(
                left: AppSpace.md,
                top: AppSpace.md,
                child: GlassSurface(
                  tier: GlassTier.chip,
                  borderRadius: AppRadii.allPill,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: AppSpace.sm,
                      vertical: AppSpace.xs,
                    ),
                    child: Text('chip', style: AppType.control),
                  ),
                ),
              ),
              Positioned(
                left: AppSpace.md,
                top: 64,
                child: GlassSurface(
                  tier: GlassTier.sheet,
                  borderRadius: AppRadii.allMedium,
                  child: const Padding(
                    padding: EdgeInsets.all(AppSpace.sm),
                    child: Text('sheet', style: AppType.control),
                  ),
                ),
              ),
              Positioned(
                left: 140,
                top: AppSpace.md,
                child: GlassSurface(
                  tier: GlassTier.nav,
                  border: true,
                  borderRadius: AppRadii.allMedium,
                  child: const Padding(
                    padding: EdgeInsets.all(AppSpace.sm),
                    child: Text('nav', style: AppType.control),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The mini player's own visual treatment, reconstructed from tokens rather
/// than the live widget — [MiniPlayer] reads a real [PlayerController], which
/// this dev-only screen has no reason to stand up. Same radius, same fill
/// strategy (artwork accent plus the lit-edge gradient, not a blur), same
/// type. If the real card and this one ever look different, this one is
/// wrong.
class _MiniPlayerMockSection extends StatelessWidget {
  const _MiniPlayerMockSection();

  @override
  Widget build(BuildContext context) {
    final ground = Theme.of(context).brightness == Brightness.dark
        ? GroundPalette.dark
        : GroundPalette.light;
    final accent = AccentPalette.from(
      HSLColor.fromAHSL(1, 265, 0.55, 0.4).toColor(),
      ground: ground,
    );

    return _Section(
      'Mini player, using the live accent',
      'The one saturated object in the phone\'s chrome, coloured by the '
          'record currently playing — not by a fixed brand blue.',
      [
        Container(
          height: AppSizes.miniPlayerHeight,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color.lerp(accent.field, accent.onField, 0.06)!,
                accent.field,
              ],
              stops: const [0, 0.6],
            ),
            borderRadius: AppRadii.allLarge,
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpace.xs,
            vertical: AppSpace.xxs,
          ),
          child: Row(
            children: [
              Container(
                width: AppSizes.miniPlayerArtwork,
                height: AppSizes.miniPlayerArtwork,
                decoration: BoxDecoration(
                  color: accent.onField.withValues(alpha: 0.14),
                  borderRadius: AppRadii.allSmall,
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Go Ghost',
                      style: AppType.title.copyWith(color: accent.onField),
                      maxLines: 1,
                    ),
                    Text(
                      'TV Girl',
                      style: AppType.metadata.copyWith(
                        color: accent.onField.withValues(alpha: 0.72),
                      ),
                      maxLines: 1,
                    ),
                  ],
                ),
              ),
              Icon(Icons.pause_rounded, size: 28, color: accent.onField),
              const SizedBox(width: AppSpace.xs),
            ],
          ),
        ),
      ],
    );
  }
}

class _EmptySection extends StatelessWidget {
  const _EmptySection();

  @override
  Widget build(BuildContext context) {
    return _Section('Empty states', 'Typography, not illustration.', [
      SizedBox(
        height: 260,
        child: EmptyState(
          headline: 'Nothing\nhere yet.',
          message: 'Add music on your PC and it will appear here.',
          actionLabel: 'Choose a folder',
          onAction: () {},
        ),
      ),
      const SizedBox(height: AppSpace.lg),
      const SizedBox(
        height: 220,
        child: EmptyState(
          headline: "Can't\nreach it.",
          message:
              'That library is asleep or on another network. '
              'Music already on this device still plays.',
          tone: EmptyTone.warning,
        ),
      ),
    ]);
  }
}

// -------------------------------------------------------------------- chrome

class _Section extends StatelessWidget {
  const _Section(this.title, this.note, this.children);

  final String title;
  final String note;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(title: title),
        const SizedBox(height: AppSpace.xxs),
        Text(
          note,
          style: AppType.metadata.copyWith(color: context.music.textSecondary),
        ),
        const SizedBox(height: AppSpace.md),
        ...children,
        const SizedBox(height: AppSpace.xxl),
      ],
    );
  }
}

class _Title extends StatelessWidget {
  const _Title(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const UtilityLabel('Component gallery', trailing: 'dev only'),
        const SizedBox(height: AppSpace.xxs),
        Text(text, style: AppType.displayFor(MediaQuery.sizeOf(context).width)),
      ],
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch(this.name, this.color);

  final String name;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 96,
          height: 56,
          decoration: BoxDecoration(
            color: color,
            borderRadius: AppRadii.allSmall,
            border: Border.all(color: context.music.divider),
          ),
        ),
        const SizedBox(height: AppSpace.xxs),
        SizedBox(
          width: 96,
          child: Text(
            name,
            style: AppType.caption.copyWith(color: context.music.textDisabled),
          ),
        ),
      ],
    );
  }
}

class _ShapeDemo extends StatelessWidget {
  const _ShapeDemo(this.label, this.shape);

  final String label;
  final ArtworkShape shape;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 72,
          height: 72,
          decoration: BoxDecoration(
            color: context.music.surfaceRaised,
            borderRadius: shape.radius(72),
          ),
        ),
        const SizedBox(height: AppSpace.xxs),
        Text(
          label,
          style: AppType.caption.copyWith(color: context.music.textDisabled),
        ),
      ],
    );
  }
}
