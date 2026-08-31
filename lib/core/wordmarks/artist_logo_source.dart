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

/// A place that can be asked for an artist's wordmark.
abstract interface class ArtistLogoSource {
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
