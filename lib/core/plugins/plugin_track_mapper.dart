/// Turning what a plugin describes into what this app files.
///
/// The SDK's models and this app's are deliberately different shapes — a
/// `SwayveTrack` credits a list of artists and knows nothing about disks, while
/// a [Track] is a row with a content hash, a sync state and a place to put a
/// downloaded file. This is the one place the two meet, so that every screen
/// downstream is holding an ordinary [Track] and no part of the interface has
/// to learn that plugins exist.
///
/// ## The two identities, and why they are what they are
///
/// [Track.id] is the media id's canonical uri. It has to be unique across the
/// whole table (it is the primary key), stable across restarts (the queue, the
/// player and "recently played" all persist it) and derivable without asking
/// anybody — and `swayve://<pluginId>/<value>` is all three by construction.
///
/// [Track.hash] is a SHA-256 of that same uri. It is not a hash of any audio,
/// and it does not pretend to be: nothing about a plugin track's bytes is known
/// until it has been downloaded, and by then the like it might already carry
/// would have to move. What the hash is *for* is identity in the like overlay —
/// `track_likes` is keyed by it — and the requirement there is that the same
/// song hashes the same way every time, including after the plugin has been
/// disabled and switched back on. Hashing the uri gives exactly that, and gives
/// it without a network round trip.
///
/// The one thing it deliberately does not give is cross-source dedup: the same
/// recording from a plugin and from the music folder are two hashes and two
/// hearts. That is the honest answer — they are different files under different
/// terms, one of which can be played on a plane — and pretending otherwise
/// would mean unliking a downloaded song by unliking a stream of it.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import '../audio/audio_quality.dart';
import '../models/alternate_names.dart';
import '../models/track.dart';

/// The [Track.hash] a plugin item is filed under.
///
/// Public so that anything wanting to ask "is this liked" about a
/// `SwayveTrack` it has not mapped yet can produce the same answer this
/// mapping will.
String pluginTrackHash(SwayveMediaId id) =>
    sha256.convert(utf8.encode(id.uri)).toString();

/// One plugin track, as a row this app can file.
///
/// [seenAt] stamps both `dateAdded` and `lastModified`. It is passed in rather
/// than read from the clock so that a whole page of results carries one moment
/// — "Recently added" sorts by it, and a page whose rows were stamped a
/// millisecond apart would shuffle itself every time the library reloaded.
///
/// [existing] is the row already in the table for this song, when there is one.
/// Everything this device knows and the plugin does not — the downloaded file,
/// its size and spec, the cached artwork, the play count — is carried across
/// from it. Without that, re-running a search would describe a song you have
/// downloaded as one you have not.
Track pluginTrackToTrack(
  SwayveTrack source, {
  required String pluginId,
  required DateTime seenAt,
  Track? existing,
  String? albumArtist,
}) {
  final id = source.id.uri;
  final artists = source.artists.isEmpty ? null : source.artistsLabel;
  // The release, when the provider identified one rather than only naming it.
  // A search result usually carries the title alone; a lookup carries both,
  // which is why opening an album is what makes its songs group properly.
  final release = source.album?.id?.uri;

  return Track(
    id: id,
    hash: pluginTrackHash(source.id),
    mediaId: id,
    albumId: release ?? existing?.albumId,
    // The primary credit's own id, when the provider gave one. Null for a
    // credit that is a name alone (`SwayveArtistRef.id == null`) and for a
    // track with no credited artist at all — both read the same as "nothing
    // to resolve this artist's own plugin activity with".
    artistMediaId: source.artists.isEmpty
        ? existing?.artistMediaId
        : source.artists.first.id?.uri,
    // Falls back to what this row already carried rather than a provider
    // that hasn't been asked properly erasing it — a search result and a
    // full lookup both mint a `Track`, and only one of them necessarily
    // says where the song lives on the service.
    sourceUrl: source.externalUrl?.toString() ?? existing?.sourceUrl,
    // Restated by the provider every time it describes the song, so the newest
    // answer is taken rather than merged with what was already known.
    explicit: source.explicit,
    // The same, and from the same reasoning: a provider that describes an item
    // twice is not remembering less about it the second time. `SwayveTrackKind`
    // defaults to `song`, which claims nothing — so a provider that draws no
    // such distinction files everything it has as ordinary music, which is what
    // a source with one catalogue actually has.
    isVideo: source.kind == SwayveTrackKind.video,
    // Restated by the provider every time it describes the song, like the two
    // above and for the same reason: this is the service's own current answer
    // about its own catalogue, not something this device learned once. A
    // recording that has since acquired enough neighbours to seed a station
    // has to be able to start offering one, and one whose station the service
    // has stopped generating has to be able to stop.
    //
    // Not merged with `existing` either. A `false` that cannot overwrite a
    // `true` is an affordance that stays on a row forever after the one page
    // that happened to claim it, and fails when tapped — which is the exact
    // failure `SwayveTrack.canSeedRadio` exists to prevent.
    canSeedRadio: source.canSeedRadio,
    title: source.title,
    // Empty when the source credited nobody, never a placeholder.
    //
    // "Unknown artist" is an answer, and it is one nothing said. Stored, it
    // stops being a gap and starts being data: it is what the row is filed
    // under, what its grouping key is built from, and what every screen then
    // repeats back as though a service had claimed it. The gap is the honest
    // record of what the catalogue holds, and it is the display's job to
    // decide what to draw in place of one.
    artist: artists ?? '',
    // The credited artists again, because a `SwayveAlbumRef` is only an id and
    // a title — the SDK does not carry an album artist separately, and there
    // is nothing better to be had. `Track.artistKey` falls back from album
    // artist to song artist, so a release that names neither still groups by
    // whatever the song itself was credited to.
    //
    // [albumArtist] is the release's own credit, and it is passed in only when
    // something actually asked the provider for the release — opening an album
    // is what does that. It is preferred because it is the answer to the
    // question being asked: the artist of a record is not the artist of each
    // song on it, and a record with a guest on two tracks credits the guest on
    // those two and the album to neither.
    //
    // Falling back to the song's own credit is what a search result gets, and
    // it is honest for one: nothing has said what the release is credited to,
    // and inventing a shared album artist to make the grid tidier would be
    // filing music under a claim nothing made. Grouping no longer depends on
    // getting this right — [Track.albumKey] prefers the release id — so the
    // cost of the fallback is now a label rather than a split library.
    albumArtist: albumArtist ?? artists ?? '',
    // Empty for a song the source filed under no release, for the same reason
    // as [artist]. `Album.displayName` already reads an empty name as unnamed
    // and puts the lead track's own title there instead, which is true rather
    // than invented — a single is not a record called "Unknown album".
    album: source.album?.title ?? '',
    trackNumber: source.trackNumber,
    discNumber: source.discNumber,
    year: source.year,
    duration: source.duration ?? Duration.zero,
    // What the audio turns out to be is not known until a source is resolved,
    // and for a plugin that only has an embed it is never known at all. `m4a`
    // is the shape of nearly everything a music service serves and is only
    // ever used to name a downloaded file — the real container is written back
    // when the download lands.
    format: existing?.format ?? 'm4a',
    // Zero until something has actually been fetched. A size guessed from a
    // bitrate and a duration would put a figure on the storage screen that no
    // amount of deleting could make true.
    fileSize: existing?.fileSize ?? 0,
    // Which library this is, in the field that already answers that question
    // for every other song in the table.
    originDeviceId: Track.originForPlugin(pluginId),
    dateAdded: existing?.dateAdded ?? seenAt,
    lastModified: seenAt,
    // Everything below is this device's own knowledge, which the plugin has
    // none of and must not be allowed to erase.
    artworkPath: existing?.artworkPath,
    localPath: existing?.localPath,
    syncState: existing?.syncState ?? SyncState.remote,
    lastPlayed: existing?.lastPlayed,
    playCount: existing?.playCount ?? 0,
    spec: existing?.spec ?? AudioSpec.unknown,
    localSpec: existing?.localSpec,
    localProfile: existing?.localProfile,
    localSize: existing?.localSize,
    // Never carried. The like lives in `track_likes` keyed by hash and is
    // joined back on by `_selectTracks`; writing it here would be this mapping
    // claiming to know something it read off a stale copy.
    //
    // The alternate names are the one exception to the paragraph above, and
    // the exception is the point of them. Everything else in this block is
    // knowledge the *device* holds and the plugin cannot see, so the plugin
    // must not overwrite it. Alternate names run the other way: the service is
    // the authority, and what this device holds is at best a transliteration
    // and at worst a machine translation.
    //
    // So they merge rather than replace, in the direction
    // [AlternateNames.mergedWith] documents — the receiver wins every
    // contested field. What the plugin published now stands, and a translation
    // this device paid quota for survives in any field the plugin said nothing
    // about. The reverse order would let a search result quietly wipe every
    // translation the row had accumulated, which is the failure this whole
    // merge direction exists to prevent.
    alternates: pluginAlternateNames(
      source,
    ).mergedWith(existing?.alternates ?? AlternateNames.empty),
  );
}

/// The other names this plugin published for [source], as this app files them.
///
/// The best alternate names in the whole system come through here. A service
/// that holds a release's own title beside the romanization its label
/// registered is stating a fact; the transliterator downstream is computing one
/// from a table, and the translation service after that is guessing. So every
/// field this produces is stamped [NameOrigin.source], and `AlternateNames`
/// merges in the direction that lets a stamped name fill a hole a guess left
/// but never the other way round — a background translation pass must not be
/// able to quietly overwrite what the service itself said.
///
/// ## Why the "original" names become aliases
///
/// The SDK lets a provider publish an *original* title, artist and album
/// alongside the romanized and translated ones, for the services that answer a
/// search in the querying market's script and keep the release's own name in a
/// second field. This app has nowhere to put that as such: [Track.title] is
/// already the canonical name and is never rewritten from here, so an original
/// title arriving separately is a second name for the same song rather than a
/// replacement for the first.
///
/// It goes into [AlternateNames.aliases], which is exactly the bucket for a
/// name that does not fit the six labelled fields — search reads aliases as it
/// reads them, so somebody typing the original script still finds the song. The
/// rejected alternative was to overwrite the title with it, on the reasoning
/// that the original is the truer name. It is, and overwriting is still wrong:
/// this mapping runs on every search result and every lookup, and a mapping
/// that rewrites titles turns one provider's habit of answering in the local
/// script into a library that renames itself depending on what was searched.
/// An original identical to what the row already carries is dropped rather than
/// stored twice.
AlternateNames pluginAlternateNames(SwayveTrack source) {
  final published = source.alternateNames;
  if (published.isEmpty) return AlternateNames.empty;

  String? clean(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  final aliases = <String>[];
  void addAlias(String? candidate, String? alreadyKnownAs) {
    final alias = clean(candidate);
    if (alias == null || alias == alreadyKnownAs?.trim()) return;
    if (aliases.contains(alias)) return;
    aliases.add(alias);
  }

  addAlias(published.originalTitle, source.title);
  addAlias(
    published.originalArtist,
    source.artists.isEmpty ? null : source.artistsLabel,
  );
  addAlias(published.originalAlbum, source.album?.title);
  for (final alias in published.aliases) {
    addAlias(alias, null);
  }

  final romanizedTitle = clean(published.romanizedTitle);
  final translatedTitle = clean(published.translatedTitle);
  final romanizedArtist = clean(published.romanizedArtist);
  final translatedArtist = clean(published.translatedArtist);
  final romanizedAlbum = clean(published.romanizedAlbum);
  final translatedAlbum = clean(published.translatedAlbum);

  return AlternateNames(
    romanizedTitle: romanizedTitle,
    translatedTitle: translatedTitle,
    romanizedArtist: romanizedArtist,
    translatedArtist: translatedArtist,
    romanizedAlbum: romanizedAlbum,
    translatedAlbum: translatedAlbum,
    aliases: aliases,
    // Sparse, keyed by field name, and only for fields that actually arrived —
    // `AlternateNames.origins` is documented as sparse precisely so that "no
    // recorded origin" and "no value" stay different answers. Aliases carry no
    // per-entry origin because the field is a list rather than a slot, and
    // there is nothing for a later writer to contest.
    origins: {
      if (romanizedTitle != null) 'romanizedTitle': NameOrigin.source,
      if (translatedTitle != null) 'translatedTitle': NameOrigin.source,
      if (romanizedArtist != null) 'romanizedArtist': NameOrigin.source,
      if (translatedArtist != null) 'translatedArtist': NameOrigin.source,
      if (romanizedAlbum != null) 'romanizedAlbum': NameOrigin.source,
      if (translatedAlbum != null) 'translatedAlbum': NameOrigin.source,
    },
  );
}

/// One of this app's rows, described the way the SDK describes a recording.
///
/// The mapping [pluginTrackToTrack] runs the other way, and this one exists
/// for a narrower reason than that one does. Two capabilities — `lyrics` and
/// `visuals` — take a whole [SwayveTrack] rather than a [SwayveMediaId],
/// because the plugin answering them is very often not the plugin that
/// published the song: a lyrics service holds no music at all, and a
/// [SwayveMediaId] another plugin minted is opaque by design. What those
/// providers can work from is the recording — a title, a credit, a running
/// time — and this is where a row becomes one.
///
/// It is deliberately lossy, and only in the direction that is safe to lose.
/// Everything omitted is either device-local knowledge no provider has any
/// business receiving (the downloaded file, its size, the play count, the
/// like) or a claim this app cannot make on the service's behalf
/// ([SwayveTrack.canSeedRadio], which is the *provider's* answer about its own
/// catalogue and would be a lie coming from here). A song off a disk maps
/// perfectly well: [SwayveMediaId] takes a plugin id, so a local row is
/// described under the [localPluginId] the caller gives it, which is the
/// asking plugin's own — the provider is being handed a description to match
/// against, not an id to look up, and the SDK says so in as many words.
SwayveTrack trackToPluginTrack(Track track, {required String localPluginId}) {
  final existing = track.mediaId == null
      ? null
      : SwayveMediaId.tryParse(track.mediaId!);
  final artist = track.artist.trim();
  final album = track.album.trim();
  return SwayveTrack(
    // The song's own media id where it has one, so a provider that *is* this
    // track's source can read it and ignore the rest. A local file has none,
    // and gets one minted under the asking plugin's namespace rather than a
    // fabricated id in somebody else's — a media id is a claim about who
    // minted it, and minting one in another plugin's name is the one thing
    // that would make this dishonest rather than merely partial.
    id: existing ?? SwayveMediaId(localPluginId, track.id),
    title: track.title,
    artists: artist.isEmpty ? const [] : [SwayveArtistRef(name: artist)],
    album: album.isEmpty ? null : SwayveAlbumRef(title: album),
    duration: track.duration == Duration.zero ? null : track.duration,
    trackNumber: track.trackNumber,
    discNumber: track.discNumber,
    year: track.year,
    explicit: track.explicit,
    kind: track.isVideo ? SwayveTrackKind.video : SwayveTrackKind.song,
  );
}

/// The artwork this plugin published for [source], or null when it published
/// none.
///
/// Only the track's own. A `SwayveAlbumRef` is an id and a title and carries
/// no image, so there is no album cover to fall back to at this point — asking
/// the plugin's `SwayveCatalogProvider` for the full album is what produces
/// one, and that is a lookup rather than a mapping.
Uri? pluginArtworkUri(SwayveTrack source) => source.artwork?.uri;
