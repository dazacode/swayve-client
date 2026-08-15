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
  static const bool enabled =
      bool.fromEnvironment('MUSICSYNC_GALLERY', defaultValue: false);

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
  AudioSpec spec = const AudioSpec(codec: AudioCodec.flac, sampleRate: 96000, bitDepth: 24),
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

class _TypeSection extends StatelessWidget {
  const _TypeSection();

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    return _Section(
      'Typography',
      'Geist. Editorial scale — the jump between roles is the composition.',
      [
        Text('YOUR\nLIBRARY', style: AppType.heroFor(width)),
        const SizedBox(height: AppSpace.md),
        Text('Kendrick Lamar', style: AppType.displayFor(width)),
        const SizedBox(height: AppSpace.sm),
        const Text('Heading — page titles', style: AppType.heading),
        const Text('Section — a run of content', style: AppType.section),
        const Text('Title — a song in a row', style: AppType.title),
        const Text('Body — running text and control labels', style: AppType.body),
        Text('Metadata — the second line of a row',
            style: AppType.metadata
                .copyWith(color: context.music.textSecondary)),
        Text('Caption — supporting only',
            style:
                AppType.caption.copyWith(color: context.music.textDisabled)),
        const SizedBox(height: AppSpace.xs),
        const UtilityLabel('Utility label', trailing: '12'),
        const SizedBox(height: AppSpace.xs),
        Text('FLAC / 24-BIT / 96 KHZ',
            style: AppType.mono.copyWith(color: context.music.textSecondary)),
      ],
    );
  }
}

class _ColorSection extends StatelessWidget {
  const _ColorSection();

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    return _Section(
      'Colour',
      'One accent. Signal Blue means "this is the live thing" and nothing else.',
      [
        Wrap(
          spacing: AppSpace.sm,
          runSpacing: AppSpace.sm,
          // The *live* palette rather than the constants. The gallery is the
          // one screen whose entire job is to show what the design system is
          // currently doing, so a swatch grid frozen on the dark defaults would
          // be the single most misleading thing in the product — it would say
          // "canvas is #090909" while standing on a white page.
          children: [
            _Swatch('canvas', music.canvas),
            _Swatch('surface', music.surface),
            _Swatch('surfaceRaised', music.surfaceRaised),
            _Swatch('divider', music.divider),
            _Swatch('accent', music.accent),
            _Swatch('accentPressed', music.accentPressed),
            _Swatch('positive', music.positive),
            _Swatch('caution', music.caution),
            _Swatch('negative', music.negative),
          ],
        ),
      ],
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
            MusicArtwork(size: 72, shape: ArtworkShape.album, label: 'To Pimp A Butterfly'),
            MusicArtwork(size: 72, shape: ArtworkShape.artist, label: 'Kendrick Lamar'),
            MusicArtwork(size: 72, shape: ArtworkShape.collection, label: 'Recently Added'),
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
            QualityBadge(AudioSpec(codec: AudioCodec.flac, sampleRate: 96000, bitDepth: 24)),
            QualityBadge(AudioSpec(codec: AudioCodec.flac, sampleRate: 44100, bitDepth: 16)),
            QualityBadge(AudioSpec(codec: AudioCodec.aac, bitrate: 256000)),
            QualityBadge(AudioSpec(codec: AudioCodec.mp3, bitrate: 128000)),
            QualityBadge(
              AudioSpec(codec: AudioCodec.flac, sampleRate: 96000, bitDepth: 24),
              detail: QualityDetail.full,
            ),
            QualityBadge(
              AudioSpec(codec: AudioCodec.mp3, bitrate: 320000, sampleRate: 44100),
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
            PlayButton(isPlaying: false, onPressed: () {}, size: PlayButton.medium),
            const SizedBox(width: AppSpace.md),
            PlayButton(isPlaying: true, onPressed: () {}, size: PlayButton.small),
            const SizedBox(width: AppSpace.md),
            const PlayButton(isPlaying: false, onPressed: null, size: PlayButton.small),
            const SizedBox(width: AppSpace.md),
            PlayButton(isPlaying: false, onPressed: () {}, size: PlayButton.small, loading: true),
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
        MusicTrackRow(track: _track(title: 'DNA.'), onTap: () {}),
        MusicTrackRow(
          track: _track(
            title: 'A Very Long Song Title That Would Normally Destroy A Layout '
                'That Had Not Been Thought About Properly',
            artist: 'An Artist With A Similarly Unreasonable Name, '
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
      tracks: [_track(number: 1), _track(title: 'luther', number: 2)],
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
      tracks: [_track(), _track(title: 'luther')],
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
        const SizedBox(
          height: 90,
          child: BleedHeadline('KENDRICK LAMAR'),
        ),
      ],
    );
  }
}

class _EmptySection extends StatelessWidget {
  const _EmptySection();

  @override
  Widget build(BuildContext context) {
    return _Section(
      'Empty states',
      'Typography, not illustration.',
      [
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
            message: 'That library is asleep or on another network. '
                'Music already on this device still plays.',
            tone: EmptyTone.warning,
          ),
        ),
      ],
    );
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
        Text(note,
            style: AppType.metadata
                .copyWith(color: context.music.textSecondary)),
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
            child: Text(name,
                style: AppType.caption
                    .copyWith(color: context.music.textDisabled))),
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
        Text(label,
            style: AppType.caption
                .copyWith(color: context.music.textDisabled)),
      ],
    );
  }
}
