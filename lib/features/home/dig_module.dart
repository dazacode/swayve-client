/// The "Dig something up" shelf, and the two widgets it is built from.
///
/// Moved out of `home_screen.dart` and made public because this shelf is no
/// longer a Home-only composition: it is a small ranked list rendered as a
/// row of records, and other slices — an artist page, a post-album-completion
/// moment — want that exact composition rather than a second one that happens
/// to look the same. See [discovery.dart]'s own doc comment for what this
/// module is and, just as importantly, what it has always refused to be.
library;

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../app/router.dart';
import '../../core/utils/formatting.dart';
import '../../design/design.dart';
import 'discovery.dart';

/// A shelf of records, offered rather than listed, with the source each one
/// came from written under it.
///
/// ## What changed, since two comments on this page argue against this
///
/// The head of Home's own file used to say *no recommendations, no
/// discovery*, and `_RecentlyAdded` leans on the same sentence to explain why
/// the section above this one is called "Recently added" instead of "For you".
/// Both have been rewritten, and this is the argument they were rewritten
/// around, because adding a module while quietly leaving comments in place
/// that reject it would make the file lie about its own decisions.
///
/// What those comments were refusing is a machine that claims to know what
/// somebody likes: a wall of covers under a heading like "Made for you" or
/// "Because you listened to", implying a similarity model that does not exist
/// and cannot be built from tags and play counts. None of that is here. There
/// is no notion of one record resembling another anywhere in this product,
/// and nothing in [digCandidates] pretends there is — it works from what has
/// been sitting unplayed, and what has just come within reach, over music
/// somebody can already reach.
///
/// Three things keep this on the right side of that line.
///
/// **A shelf, never a wall.** A grid of twelve suggestions is a claim to
/// judgement — it says *these* twelve, ranked, and invites the reading that
/// the app knows why. A capped row of at most [shelfSize] records — three by
/// default, never more than what [DiscoveryPick.provenance] can honestly
/// caption one at a time — is an offer that can be turned down with one tap,
/// and "Shuffle another" is that tap.
///
/// **The provenance is mandatory.** "From Alex's Library" is the whole
/// account this module gives of itself, per record, and it is a fact rather
/// than an inference: somebody's music is on a machine, and that machine is
/// answering. It comes out of [DiscoveryPick] and is rendered exactly as it
/// arrives — rewording it here is how a factual line turns into a claim, one
/// screen at a time.
///
/// **The heading asks.** "Dig something up" is an invitation to go looking;
/// it says nothing about what will be found and takes no credit for it.
/// Every heading that would fit the same composition and claim otherwise —
/// the daily mix, the made-for-you, the because-you-listened-to — is exactly
/// the sentence this module has always refused, and a row of three instead of
/// one would not have made any of them true.
///
/// ## The walk, not a draw
///
/// "Shuffle another" is the wrong word for what it does, and it is the right
/// word for what it means. It steps the whole window one [shelfSize] further
/// down a ranking that was computed once, so the second press always shows
/// picks four through six and the third press always seven through nine. A
/// genuine random draw would repeat itself within a handful of presses on a
/// pool of twelve — which reads as the button being broken — and it would
/// also make the module non-reproducible, so nobody looking at a screenshot
/// could ever say why those records were on it.
class DigModule extends StatefulWidget {
  const DigModule({required this.picks, this.shelfSize = 3, super.key});

  /// The ranking, best first. Never empty: the caller draws neither this nor
  /// its heading when [digCandidates] comes back with nothing, because a
  /// module that appears in order to announce it has nothing to say is a
  /// module people learn to scroll past.
  final List<DiscoveryPick> picks;

  /// How many cards the shelf shows at once, and how far "Shuffle another"
  /// steps the window each press.
  ///
  /// Defaults to three for the same reason [digCandidates] defaults its own
  /// `shelfSize` to three: a row you could point at and count on one hand.
  /// [DigModule] never draws more cards than [picks] actually has, so a
  /// shorter ranking — a small library, a diversify pass that had less to
  /// work with — quietly shows fewer records rather than repeating one to
  /// fill the row.
  final int shelfSize;

  @override
  State<DigModule> createState() => _DigModuleState();
}

class _DigModuleState extends State<DigModule> {
  /// How far down the ranking the shuffling has walked, in picks rather than
  /// windows.
  ///
  /// It only ever goes up; the wrap happens where it is read, and there is a
  /// reason to keep those apart. Storing an already-wrapped value would mean
  /// holding an index against a list that is recomputed on every rebuild of
  /// Home — one that can come back shorter, leaving the stored figure
  /// pointing past the end of it. A step count is a fact about how many times
  /// somebody pressed the button, which no rebuild can invalidate.
  int _step = 0;

  @override
  Widget build(BuildContext context) {
    final picks = widget.picks;
    if (picks.isEmpty) return const SizedBox.shrink();

    // The modulo lives here rather than in [_another] because the ranking is
    // recomputed on every rebuild of Home and can come back shorter than it
    // was — a library going away takes its albums with it. Wrapping at the
    // point of use means a window start that is now past the end lands
    // somewhere real instead of throwing, which is the failure a stored
    // index invites.
    final windowStart = _step % picks.length;
    // Never more cards than there are picks — wrapping the window past the
    // end of a short list would otherwise show the same record twice in the
    // same row, which is a visibly broken shelf rather than a small one.
    final count = math.min(widget.shelfSize, picks.length);
    final window = [
      for (var i = 0; i < count; i++) picks[(windowStart + i) % picks.length],
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        // Cards share [_RecordShelf]'s own bounds: a card wider than the
        // narrowest thing the album grid is willing to draw would make this
        // the largest artwork in the product outside a poster screen, and a
        // card narrower than 140 stops reading as a record at all.
        const spacing = AppSpace.sm;
        final available = constraints.maxWidth - spacing * (count - 1);
        final width = (available / count).clamp(140.0, AppSizes.gridMinTile);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < window.length; i++) ...[
                  if (i > 0) const SizedBox(width: spacing),
                  DigCard(pick: window[i], width: width),
                ],
              ],
            ),
            const SizedBox(height: AppSpace.md),
            // Outlined rather than filled. A filled button is the accent
            // colour and reads as the thing to do on the page; the thing to
            // do here is listen to a record above it, and this is the way to
            // decline all of them at once.
            OutlinedButton.icon(
              onPressed: _another,
              icon: const Icon(Icons.shuffle_rounded, size: 18),
              label: const Text('Shuffle another'),
            ),
          ],
        );
      },
    );
  }

  void _another() => setState(() => _step += widget.shelfSize);
}

/// One suggestion on the shelf: a poster field in the record's own colour,
/// the cover inset into it, and a caption under that.
///
/// The same composition as `_RecordCard` in `home_screen.dart`, deliberately.
/// This is still a record on Home and there is no reason for it to be a
/// different kind of object because of how it was chosen — a distinct
/// treatment would be the page marking suggested music out as a separate
/// class of thing, which is the opposite of the point.
///
/// Handles both shapes [DiscoveryPick] can take. An [AlbumPick] and a
/// [TrackPick] draw the same field and the same inset cover — the cover is
/// always the album's, because a track has no artwork of its own — and differ
/// only in what [DigCaption] writes underneath.
class DigCard extends StatelessWidget {
  const DigCard({required this.pick, required this.width, super.key});

  final DiscoveryPick pick;
  final double width;

  /// The inset the cover and the caption share, as on `_RecordCard`.
  static const _inset = AppSpace.sm;

  @override
  Widget build(BuildContext context) {
    final album = switch (pick) {
      AlbumPick(:final album) => album,
      TrackPick(:final album) => album,
    };

    void open() => AppNavigator.openAlbum(context, album);

    // The provenance is in the label as well as on screen. It is the one
    // line here that a sighted reader gets for free from the layout and a
    // screen reader would otherwise lose entirely to the exclusion below.
    final label = switch (pick) {
      AlbumPick(:final album) => joinParts([
        album.displayName,
        album.artist,
        pick.provenance,
      ], separator: ', '),
      TrackPick(:final track, :final album) => joinParts([
        track.title,
        album.displayName,
        pick.provenance,
      ], separator: ', '),
    };

    return Semantics(
      button: true,
      label: label,
      // The node carries the tap itself — see `_ShelfTitle` in
      // `home_screen.dart` for why excluding the children takes the action
      // with it.
      onTap: open,
      excludeSemantics: true,
      // The same compression `_RecordCard` takes, because it is the same
      // object: a filled poster field, with nothing behind it for a wash to
      // be seen on.
      child: Pressable(
        onTap: open,
        overlay: false,
        pressedScale: Pressable.cardScale,
        child: SizedBox(
          width: width,
          child: PosterField(
            artworkPath: album.artworkPath,
            seed: album.key,
            // Bounded, like the shelf cards and for the same reason: on the
            // light ground a pale record's field meets the page at about
            // 1.3:1 and the card has no edge at all without the hairline.
            bounded: true,
            borderRadius: AppRadii.allLarge,
            child: Padding(
              padding: const EdgeInsets.all(_inset),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  MusicArtwork(
                    size: width - _inset * 2,
                    shape: ArtworkShape.album,
                    path: album.artworkPath,
                    label: album.displayName,
                  ),
                  const SizedBox(height: _inset),
                  DigCaption(pick: pick),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The lines on the field under a [DigCard]'s cover: the record — or the
/// song — who made it, and where it is.
///
/// A widget of its own, and not for tidiness. [PosterSurface.inkOf] walks
/// *up* the tree looking for a poster, so calling it from [DigCard]'s own
/// `build` — which is the `build` that creates the [PosterField] — searches
/// from above that field, finds nothing, and falls back to the ground's
/// `textPrimary`. On the dark ground that is invisible and on the light one
/// it is black type on a yellow record, with no error thrown and no test to
/// fail. `_RecordCaption` and `_FeatureCardCaption` in `home_screen.dart`
/// both exist for exactly this reason and say so; this is the third time,
/// which is a good sign that the trap is a property of the composition
/// rather than a mistake somebody made once.
class DigCaption extends StatelessWidget {
  const DigCaption({required this.pick, super.key});

  final DiscoveryPick pick;

  @override
  Widget build(BuildContext context) {
    final ink = PosterSurface.inkOf(context);
    final inkSoft = PosterSurface.inkSoftOf(context);

    // The primary and secondary lines say different things depending on what
    // was picked. An album's is "the record, then who made it" — the same
    // pair a shelf of albums has always shown. A track's is "the song, then
    // the record it sits on", so the caption reads as *a song on this album*
    // rather than misquoting the track title as an album name.
    final (primary, secondary) = switch (pick) {
      AlbumPick(:final album) => (album.displayName, album.artist),
      TrackPick(:final track, :final album) => (track.title, album.displayName),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          primary,
          style: AppType.title.copyWith(color: ink),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        Text(
          secondary,
          style: AppType.metadata.copyWith(color: inkSoft),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: AppSpace.xxs),
        // Rendered exactly as it arrives — see [DiscoveryPick.provenance],
        // which is written where the libraries are known and where "On this
        // iPhone" can be told from "From YouTube". Reworded here it would
        // drift from what the rest of the product calls the same sources.
        //
        // A caption rather than a `UtilityLabel`: uppercasing it would turn a
        // half-sentence into a category heading, and the line is a small
        // piece of prose about where a record came from.
        Text(
          pick.provenance,
          style: AppType.caption.copyWith(color: inkSoft),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }
}
