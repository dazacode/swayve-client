/// Which of a song's names a screen puts in front of somebody.
///
/// The only place in the app that chooses. Search deliberately does not — see
/// `searchableNames`, which reads every name a track has without asking anybody
/// what they would rather look at, because a preference about *reading* is not
/// a statement about what somebody is *hunting for*.
///
/// The three functions here are the same function three times, and they are
/// written out rather than folded into one `displayName(track, field, mode)`
/// because the call sites read better for it: a list tile asks for
/// `displayTitle(track, mode)` and a header asks for `displayArtist`, and
/// neither should have to name a field with a string or an enum to get there.
library;

import '../models/track.dart';

/// Which name a screen shows.
enum TitleDisplay {
  /// The name the record itself carries, in the script whoever released it
  /// chose — the only mode guaranteed to be what is actually printed on the
  /// sleeve, and the fallback every other mode collapses to when nothing else
  /// is known.
  ///
  /// Not the shipped default, though it reads like the conservative choice.
  /// `TitleDisplayController` starts at [both] and argues the case there: an
  /// English-titled library looks identical under all three, so defaulting to
  /// [both] costs that person nothing, while defaulting here would leave the
  /// feature invisible until somebody went looking for it in Settings.
  original,

  /// The translation, when there is one.
  ///
  /// "When there is one" is doing real work: on an English-titled library this
  /// mode is indistinguishable from [original], and that is correct rather than
  /// a shortcoming. A person who switched this on wants to be able to read
  /// their music; they did not ask to be told, once per row, that a song in
  /// their own language did not need translating.
  translated,

  /// Both, original first, on two lines.
  ///
  /// The mode for somebody who is learning the language, or who knows the song
  /// by one name and their friends know it by the other. Original first because
  /// the original is the fact and the translation is the gloss, and a list that
  /// led with the gloss would be a list where the actual name of the record is
  /// the small grey line underneath it.
  both,
}

/// What to put where the song's title goes.
String displayTitle(Track track, TitleDisplay mode) => _choose(
      canonical: track.title,
      alternate: _bestAlternate(
        translated: track.alternates.translatedTitle,
        romanized: track.alternates.romanizedTitle,
      ),
      mode: mode,
    );

/// What to put where the artist's name goes.
String displayArtist(Track track, TitleDisplay mode) => _choose(
      canonical: track.artist,
      alternate: _bestAlternate(
        translated: track.alternates.translatedArtist,
        romanized: track.alternates.romanizedArtist,
      ),
      mode: mode,
    );

/// What to put where the album's name goes.
String displayAlbum(Track track, TitleDisplay mode) => _choose(
      canonical: track.album,
      alternate: _bestAlternate(
        translated: track.alternates.translatedAlbum,
        romanized: track.alternates.romanizedAlbum,
      ),
      mode: mode,
    );

/// The alternate worth showing, of the two kinds that might exist.
///
/// A translation first, because that is what somebody asking to read their
/// library in their own language meant. A romanization second, because it is
/// still an enormous improvement on a script they cannot read at all — *Yoru ni
/// Kakeru* is something a person can say out loud, recognise on a poster and
/// type into a search box, and 夜に駆ける is none of those things to somebody
/// who does not read Japanese.
///
/// Null when neither exists, which is the ordinary case and is what makes every
/// mode fall back to the canonical name.
String? _bestAlternate({
  required String? translated,
  required String? romanized,
}) {
  for (final candidate in <String?>[translated, romanized]) {
    if (candidate != null && candidate.trim().isNotEmpty) return candidate;
  }
  return null;
}

/// The one rule, applied three times.
///
/// Every mode falls back to [canonical] when there is no alternate, and the
/// fallback is total: never an empty string, never a dash, and above all never
/// a "no translation available" placeholder. A row that announced its own
/// missing metadata would be the app talking about itself in the middle of
/// somebody's library, and the honest answer to "show me this in English" for a
/// song that is already in English is simply to show it.
///
/// [both] collapses to one line rather than printing the same name twice when
/// the alternate turns out to equal the canonical name, which happens when a
/// source publishes a "translation" that is really the original.
String _choose({
  required String canonical,
  required String? alternate,
  required TitleDisplay mode,
}) {
  if (alternate == null || alternate.trim() == canonical.trim()) {
    return canonical;
  }
  return switch (mode) {
    TitleDisplay.original => canonical,
    TitleDisplay.translated => alternate,
    TitleDisplay.both => '$canonical\n$alternate',
  };
}
