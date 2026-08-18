/// Which library a song belongs to, answered from the library list alone.
///
/// One rule, in one place, because there are now three callers who must not be
/// allowed to disagree: the grouping that heads a run of tracks with a source
/// name, the federated search that buckets and filters results by source, and
/// anything after them. When two of those had their own idea of what a source
/// was, the app printed *NOT CONNECTED* over a service that was answering; see
/// the note in [sourceIdFor] for exactly how.
///
/// Deliberately free of `MobileController`, and that is not tidiness. Pulling
/// the mobile controller in here would pull the sync engine, the plugin host
/// and the network stack in behind it, into a function that compares two
/// strings — and into every test of ranking and deduplication that touches it.
/// The one thing the controller genuinely knows is offered as [fallback].
library;

import '../models/music_library.dart';
import '../models/track.dart';

/// The bucket for tracks whose library this phone can no longer name.
const unknownSourceId = '';

/// What a group of tracks with no library left to name is called.
///
/// Deliberately not "Not connected", which is what this used to say and what
/// [MusicLibrary.statusLabel] still says for a pairing that has lapsed. That
/// phrase means something specific — *there is a library here and it is out of
/// reach* — and it was being printed over plugin results that were connected,
/// answering and perfectly playable. Reusing a word that names a fixable state
/// for a state nobody can fix teaches people that the word means nothing.
///
/// This is the honest version: the song is in the library, and the library it
/// came from is not one this phone can name any more. Nothing is being
/// promised and there is nothing to reconnect to.
const unknownSourceLabel = 'Unknown source';

/// Which library holds [track], as an id [MusicLibrary.id] would answer to.
///
/// [known] is the set of library ids currently in play — composed once by the
/// caller and passed in, because composing a [MusicLibrary] counts that
/// library's songs out of the whole track table and doing it per track would
/// walk the table once per track.
///
/// ## The bug this exists to have fixed
///
/// This used to be one line inside `groupTracksBySource`: a downloaded song
/// belonged to this phone, and everything else was resolved with
/// `mobile.deviceForTrack(track)`. That lookup searches the **devices** table —
/// paired computers, and nothing else. A plugin track's [Track.originDeviceId]
/// is `plugin:<id>`, which is not a device and never will be, so every
/// SoundCloud and YouTube Music result fell through to [unknownSourceId] and
/// was headed *NOT CONNECTED* over a service that was answering at the time.
///
/// What makes that galling is that the answer was already in the room. [known]
/// comes from the caller's own library list, and that list has included plugin
/// libraries since `MobileController.libraries` started appending them — the
/// resolver was simply asking the narrower question. So the origin is checked
/// against the libraries first and anything else second, which costs a set
/// lookup and gets every kind of library right instead of one kind.
///
/// [fallback] carries the one piece of knowledge no id comparison can: a row
/// stamped with no origin at all — synced before tracks carried one — belongs
/// to whichever computer this phone is actually talking to, which only
/// `MobileController` knows. Null where that question cannot arise.
///
/// The genuinely unknown case survives on purpose: a song stamped with a
/// computer this phone has since forgotten has no name to offer and answers
/// [unknownSourceId], which reads as [unknownSourceLabel].
String sourceIdFor(
  Track track,
  Set<String> known, {
  String? Function(Track track)? fallback,
}) {
  // Held here wins over held anywhere else: a downloaded copy plays with every
  // computer in the house switched off, and that is the one thing worth saying
  // about where a song is.
  if (track.isPlayableOffline) return MusicLibrary.thisDeviceId;

  final origin = track.originDeviceId;
  if (origin != null && known.contains(origin)) return origin;

  final guessed = fallback?.call(track);
  if (guessed != null && known.contains(guessed)) return guessed;

  return unknownSourceId;
}
