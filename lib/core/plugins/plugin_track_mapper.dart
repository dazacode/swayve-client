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
