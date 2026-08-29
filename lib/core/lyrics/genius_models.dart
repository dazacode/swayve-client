/// What Genius answers with, stripped down to the parts this app uses.
///
/// Genius has no lyric text and no timestamps at all — see `genius_client.dart`
/// for the full argument. What it does have is a search index good enough to
/// verify a song, and a pile of crowd-sourced annotations attached to
/// fragments of the lyrics. These three classes are that half of the picture;
/// `lrclib_client.dart` is the other half.
library;

/// One song Genius's search turned up.
///
/// Deliberately thin: a search hit is a candidate to be scored, not a
/// finished answer, and everything scoring needs beyond this is either not
/// something a search result carries (duration, album, year) or is read
/// straight off [Track] on the query side.
class GeniusSongHit {
  const GeniusSongHit({
    required this.id,
    required this.title,
    required this.primaryArtistName,
    this.url,
  });

  /// Genius's own id for this song. Opaque outside their API — passed back
  /// verbatim to [GeniusClient.referents].
  final String id;

  final String title;
  final String primaryArtistName;

  /// The song's page on genius.com, when Genius gave one.
  final Uri? url;
}

/// One person's note on a fragment of the lyrics.
///
/// Community data, not editorial fact — see [GeniusReferent] for why a
/// missing or malformed field here is treated as absent rather than as a
/// reason to throw.
class GeniusAnnotation {
  const GeniusAnnotation({
    required this.bodyPlain,
    this.blocks = const [],
    this.votesTotal = 0,
    this.authorName,
    this.url,
  });

  /// The annotation's full text, already flattened to plain text by asking
  /// Genius for `text_format=plain` — including any picture a contributor
  /// pasted as a bare link rather than through Genius's own image embed,
  /// since that link is still just text as far as `plain` is concerned.
  /// [blocks] is the version actually worth rendering; this is kept
  /// alongside it as the one flat string other code might reasonably want.
  final String bodyPlain;

  /// [bodyPlain], split into the order-preserving run of words and pictures
  /// [AnnotationEntry] draws — see [AnnotationBlock].
  ///
  /// Empty for an annotation that never went through [GeniusClient]'s own
  /// parsing: a hand-built one in a test, or one read back from a cache
  /// entry saved before this existed. [AnnotationEntry] falls back to
  /// [bodyPlain] as a single text block in that case, so nothing here is
  /// required to have a whole annotation to show.
  final List<AnnotationBlock> blocks;

  /// How the community has voted on this note. Ordering only.
  final int votesTotal;

  /// Who wrote it, when Genius says.
  final String? authorName;

  /// The annotation's own page on genius.com, when there is one.
  final Uri? url;
}

/// One piece of an annotation's body, kept in the order Genius's crowd wrote
/// it.
///
/// An annotation's "text" is not always only text — a contributor pasting a
/// picture mid-sentence, as a bare link rather than Genius's own embed
/// syntax, is common enough that flattening everything to one string either
/// buries the picture as a wall of URL characters or (worse) discards where
/// it actually sat relative to the words around it. This is exactly the two
/// things this app knows how to draw, kept in reading order — nothing
/// richer, since Genius's real markup (bold, a link inside a sentence, a
/// list) has no renderer here either.
sealed class AnnotationBlock {
  const AnnotationBlock();
}

/// A run of the annotation's own words.
class AnnotationTextBlock extends AnnotationBlock {
  const AnnotationTextBlock(this.text);
  final String text;
}

/// A picture — wherever in the note it was pasted or embedded.
class AnnotationImageBlock extends AnnotationBlock {
  const AnnotationImageBlock(this.url);
  final Uri url;
}

/// One fragment of a song's lyrics, and what has been written about it.
///
/// [fragment] is Genius's own quoted excerpt — usually a line or two — which
/// `annotation_mapper.dart` matches against LRCLIB's lines to find where an
/// annotation belongs in a synced view. Genius's line breaks and LRCLIB's
/// rarely agree exactly, which is why that matching is fuzzy rather than
/// exact.
class GeniusReferent {
  const GeniusReferent({required this.fragment, required this.annotations});

  final String fragment;

  /// Almost always one entry; kept as a list because Genius allows more than
  /// one annotation per fragment and dropping the others would be throwing
  /// away real community content for no reason.
  final List<GeniusAnnotation> annotations;
}
