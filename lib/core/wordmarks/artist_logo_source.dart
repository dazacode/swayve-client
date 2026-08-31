/// Where a wordmark comes from, as far as the rest of the app is concerned.
///
/// One question, asked of a MusicBrainz artist id: is there a logo for this
/// artist, and where. Everything a particular provider needs beyond that —
/// its base URL, its key, its rate limit, the shape of its JSON — belongs
/// inside the implementation and nowhere else.
///
/// ## Why an interface for one implementation
///
/// [AudioDbLogoSource] is the only one today, and it is a reasonable one:
/// free, keyless in practice, and keyed by MBID so it needs nothing from us
/// but the id. It is also capped at about 500 pixels wide, which is thin for
/// a wordmark on a tablet.
///
/// fanart.tv publishes the same asset as `hdmusiclogo` at roughly twice the
/// resolution, keyed by the same MBID — and asks for an API key the person
/// running the app would have to supply themselves. That is a settings
/// screen, a stored secret and a consent question, none of which is worth
/// building before anyone has asked for it. What *is* worth doing now is
/// making sure it can be added later without touching a call site: a second
/// class implementing this, chosen where the one implementation is
/// constructed today. Nothing above this line knows which provider answered.
library;

/// What a source found, beyond the address itself.
///
/// [ArtistLogoSource] hands back a bare [Uri] because TheAudioDB knows
/// nothing else about the file it names. A source that *does* know more — a
/// brand colour the mark was drawn to sit on, say — needs somewhere to put
/// it, and a widened return type is cheaper than a second lookup asking the
/// same provider the same question again.
class ArtistLogoAsset {
  const ArtistLogoAsset({required this.url, this.backgroundColor});

  /// Where the wordmark is published.
  final Uri url;

  /// The provider's own background colour for this mark, as six hex digits
  /// with no leading `#`, or null when the provider did not say.
  ///
  /// A wordmark is usually one flat colour, and which colour it is says
  /// nothing about which ground it was meant to sit on: a white mark and a
  /// black one are the same brand, drawn for opposite pages. Guessing from
  /// the pixels gets that backwards half the time, so a provider that
  /// publishes the intended ground is worth listening to.
  final String? backgroundColor;
}

/// A place that can be asked for a wordmark by the artist's name alone.
///
/// Deliberately separate from [ArtistLogoSource] rather than a widening of
/// it. The two are not variations on one lookup: an [ArtistLogoSource] is
/// keyed by MusicBrainz id and therefore costs a MusicBrainz search before it
/// can be asked anything, while this one is keyed by the name the app already
/// has. Folding them together would force every implementation to declare a
/// key it cannot use, and would hide the thing that actually matters at the
/// call site — that asking one of these is strictly cheaper, and asking it
/// first can make the MusicBrainz hop unnecessary altogether.
abstract interface class NamedArtistLogoSource {
  /// A short stable tag recorded on the row this source answers, so a source
  /// added later can tell which artists were never asked. See
  /// [ArtistLogo.source].
  String get sourceId;

  /// [name]'s wordmark, or null when this source has none for that artist.
  ///
  /// Null is the ordinary answer, exactly as in [ArtistLogoSource.logoFor],
  /// and an unreachable service answers null rather than throwing for the
  /// same reason: the caller draws a header, and a header has one thing to do
  /// when a lookup does not work out.
  Future<ArtistLogoAsset?> logoFor({required String name});

  /// Releases whatever connection this source holds.
  void close();
}

/// A place that can be asked for an artist's wordmark.
abstract interface class ArtistLogoSource {
  /// A short stable tag recorded on the row this source answers. See
  /// [NamedArtistLogoSource.sourceId].
  String get sourceId;

  /// Where [mbid]'s wordmark is published, or null when this source has none
  /// for that artist.
  ///
  /// Null is the ordinary answer and not an error — most artists have no
  /// wordmark on any provider. An implementation that cannot reach its
  /// service returns null too rather than throwing: a missing logo is a
  /// header that shows the artist's name as text, which is the same thing
  /// the page did before this feature existed.
  Future<Uri?> logoFor({required String mbid});

  /// Releases whatever connection this source holds. Lifecycle only — the
  /// lookup surface above is deliberately one method.
  void close();
}
