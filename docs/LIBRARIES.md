# Libraries

The mobile app's organising idea, and the thing to read before changing
anything about pairing, availability, downloads or the four tabs.

> **Swayve Mobile is the player. Computers and other paired devices are music
> libraries.**

The whole product follows from that sentence. A person connects a library,
finds music, and listens. They never need to know that a library is an HTTP
server on port 45777, and nothing in the interface is allowed to tell them.

---

## 1. What a library is

A **library** is an authorised source of music — not "my computer".

That distinction is the reason this document exists. The app began as a sync
tool between one PC and one phone, and every name in it assumed the far end
belonged to whoever was holding the phone. It no longer does, and the model has
to be able to say so before sharing is built rather than after.

`lib/core/models/music_library.dart` holds three types.

### `LibraryKind`

| kind | what it is | can it go away? |
|---|---|---|
| `thisDevice` | the phone itself | never |
| `myComputer` | a machine this person owns | when it sleeps |
| `sharedLibrary` | somebody else's | when they say so, or when it sleeps |

`thisDevice` is a real entry in the list, not a special case drawn above one.
Explore lists one uniform set of sources, and the phone's own downloads are the
first of them — a list of "everywhere your music is" that omitted the music
actually in your hand would be describing a different product.

### `LibraryGrant`

What a library permits: `allowStreaming`, `allowDownload`, and an optional
`expiresAt`. `LibraryAccessWindow` maps the durations a person picks (Always,
24 hours, 7 days) onto that timestamp.

**The defaults are total, deliberately.** A computer too old to send a grant is
read as granting everything, because that is exactly what it does. Anything
stricter would take away downloads that worked before the update. The one place
that default lives is `LibraryGrant.fromJson`, which turns `null` into
`LibraryGrant.full`.

Ask `allowsDownloadNow()` / `allowsStreamingNow()` rather than reading the
booleans. They fold in the expiry, and "may I download this" that forgets to
check whether access has lapsed is the bug those methods exist to make hard to
write.

### `MusicLibrary`

The composed view: id, name, kind, grant, `trackCount`, `link`, `addedAt`,
`lastConnectedAt`. Built by `MobileController.libraries`, never stored whole.

Three of its fields are facts on disk, one is a cached count, and `link` is true
only for as long as it takes somebody to walk out of the house. Writing that
last one down would mean a library claiming to be connected on every cold start.

**`trackCount` is cached on purpose.** Explore has to be able to say "724 songs"
for a computer that is currently asleep. A source that forgot its own size the
moment it went offline reads as broken rather than as away.

---

## 2. The four states are independent

This is the part most likely to be quietly undone by a future change, so it is
worth being exact. These are four separate facts about a song, and none of them
implies another:

| state | where it lives | what it means |
|---|---|---|
| **Liked** | `track_likes(hash, liked_at)` — its own table | somebody saved this recording |
| **Downloaded** | `tracks.sync_state` + `tracks.local_path` | the audio is on this phone |
| **Available** | computed, never stored | something that can serve it is reachable *right now* |
| **Source** | `tracks.origin_device_id` | which library it came from |

Every combination is legal and several are ordinary: liked but not downloaded
and not available; downloaded but not liked; liked and downloaded and available.

Two of these deserve their placement explained.

**Liked is keyed by content hash, in a table of its own.** Not a column on
`tracks`, because a rescan rewrites `tracks` wholesale from what the files say
and would erase every heart silently. A hash survives renaming, moving,
re-indexing and the "Rebuild library" button.

**Available is never persisted.** It folds in whether the machine holding the
audio happens to be awake, which no column can answer because it stops being
true the moment somebody leaves the room. It is `TrackAvailability`
(`onDevice` / `streamable` / `unavailable`) and it is computed by
`MobileController.standingFor`.

### Hidden is a fifth thing, and it is not availability

A library can be **hidden**: its music comes out of the browsing lists without
anything being disconnected. Three libraries at once is three shelves of
somebody else's music mixed into yours, and hiding is how you put two of them
away.

The distinction that has to survive every future change:

| | offline | hidden |
|---|---|---|
| what it is | something that happened *to* a library | a decision made *about* one |
| set by | the world | the person holding the phone |
| the way back | reconnect | un-hide |
| can its songs play? | no | **yes** — they stream, and downloads play offline |

So hiding never touches `isReachable`, `canStream`, `canDownload` or
`standingFor`. A hidden library reached through a liked song plays exactly as it
did before. Never draw a hidden library as unavailable, and never grey out music
that works.

Hiding does not reach into what somebody saved:

- **Liked** songs from a hidden library stay in Liked.
- **Downloaded** songs from a hidden library stay in On Device and stay playable.

Mechanically this is a second predicate on the store — `isExcluded` — held apart
from `isHidden` for one reason: the "list music from libraries that are away"
switch answers a question about *availability*, and must not be able to overrule
somebody who said they did not want a whole library in their lists. The two
counts are reported separately for the same reason (`hiddenCount` versus
`hiddenLibraryTrackCount`): each has a different way back, and one figure
covering both would offer a switch that does not work.

### The rule that ties them together

> **A liked song is never hidden for being out of reach.**

The phone filters unplayable music out of its listings by default — a list where
four songs in five do nothing when tapped is a list you stop trusting. A liked
song is exempt.

The rule lives in `LibraryStore._rederive()`, not in the caller that supplies
the predicate, so it holds no matter who sets the rule:

```dart
: _allTracks.where((t) => t.liked || !hidden(t)).toList();
```

A like is a statement that this song is part of somebody's collection. Watching
it disappear when a friend shuts their laptop would teach people never to like
remote music again. It stays listed and it stays inert: dimmed, naming the
library that holds it, and explaining itself on a tap.

Because that rule exists, `setLiked` and `setAlbumLiked` have to re-derive when
a like could change what is listed — see `_changesVisibility`, which limits the
re-derive to the songs the rule would otherwise hide so that hearting a track
does not regroup the whole library.

---

## 3. Storage

Schema version **10**. `devices` is the library registry:

```
id, name, token, host, port, paired_at, last_seen,
kind, allow_streaming, allow_download, access_expires_at, track_count,
hidden
```

`PairedDevice` is the credential half — an address, a token, and the terms the
far end agreed to. `MusicLibrary` is the product half. They are separate because
one is written to disk and the other includes a link state that must not be.

Two upsert subtleties worth not breaking:

- `track_count` is only overwritten by a larger-than-zero value. Re-pairing
  reissues a token before any sync has run, and would otherwise zero the count.
- `origin_device_id` is `COALESCE`d, so a track never loses its source.
- `hidden` is never touched by an upsert. Reconnecting to a library says nothing
  about whether somebody wants it in their lists, and un-hiding it behind their
  back would undo a deliberate choice at the moment they were doing something
  else.

## 3a. Deleting a download

Deleting a download turns a *file on this phone* back into a *song in a
library*: `sync_state` goes to `remote`, `local_path` is cleared, and the row,
the like and the source all survive. If that library is connected the song
streams as normal; if it is not, the song reads as offline until it is
connected again and re-downloaded.

That last case is the whole risk in the feature, and it is why
`MobileController.strandedBy(tracks)` exists — it counts how many of a set
nothing would be able to play afterwards. Every confirmation that removes
downloads says that number out loud *before* the tap, and says something much
lighter when it is zero, because a warning shown every time is a warning nobody
reads.

The v9 migration defaults every existing pairing to `myComputer` with
`LibraryGrant.full`. That is not a neutral guess — until sharing existed, a
pairing could only have been this person's own computer serving everything
forever. It also backfills `track_count` from the mirror, so a library is not
briefly described as empty.

---

## 4. The wire

Protocol version **5**. The pairing reply carries a `grant`; absence means
unrestricted (§1 above).

Enforcement:

- `403` — the token is valid and the answer is still no. **Deliberately not
  `401`**, which the phone treats as "this pairing is dead" and would act on by
  offering to pair again. An expired grant is not a dead pairing.
- The audio route serves both listening and keeping, and the same range GET
  starts either. The phone declares which by sending `?download=1` when the
  bytes are being kept, so a stream-only library can refuse a copy while still
  streaming.

**What that is worth, stated plainly:** a phone that lied would get the bytes
anyway. This is not a security boundary and nothing here pretends otherwise —
the token already grants read access to the whole library over unencrypted LAN
HTTP. What it buys is that the two honest cases stay distinguishable, so both
ends agree on what happened instead of one silently doing what the other forbade.

---

## 5. Navigation

Four destinations, each answering one question:

| tab | question |
|---|---|
| **Home** | what have I been listening to? |
| **Library** | what music have I personally saved? |
| **Explore** | what music can I currently access? |
| **Settings** | manage Swayve, libraries, playback, audio, storage |

**Library changed meaning.** It used to be Songs/Albums/Artists over everything
on the PC. It is now what this person has saved — **On Device** and **Liked** —
and the whole catalogue moved to Explore. Browsing everything you can reach is a
different question from browsing what you kept, and one tab cannot be both.

**Explore was Search.** "Search" named the control; Explore names the place.
Search is one thing you do there, alongside seeing which libraries are answering
and browsing any of them on its own.

Search is **universal**: one query over everything reachable, with track results
grouped under quiet source headings so the result set stays unified while still
saying where each thing lives. There is deliberately no per-library search box.

`ShellNavigation.exploreTab` is index 2. Settings is appended at 3 so the three
older index constants keep pointing where they always did.

---

## 6. Language

Availability is a property of distributed libraries, not a fault.

The banned framing is the one this replaced: **"687 songs not available right
now"**, which made the app read as broken every time somebody left the house.
Say what is within reach instead:

```
On this iPhone     37 songs
Available now      1,284 songs across 3 libraries
```

and, for a library that is asleep:

```
Sean's PC
Offline · Last connected 2 hours ago
```

Other standing rules:

- A music source is a **library**. "Device" means this phone.
- Individual items are **Downloaded** or **Saved to this device** — never
  "synced". Sync survives only as the background whole-library operation.
- Never name the far end generically when its name is known. "Sean's PC" beats
  "your computer", and on a phone that can reach several, "your computer" is a
  guess.
- Status is never carried by colour alone. Every state has a word; the shared
  vocabulary is `Availability` in `lib/design/components/status_label.dart`.

---

## 7. Desktop and mobile have different jobs

**Desktop** is the library host and manager: choosing folders, importing,
editing metadata and artwork, pairing devices, granting access, serving audio.

**Mobile** is the player: listening, browsing, searching, liking, downloading,
offline playback, connecting to libraries, playback preferences.

Do not duplicate desktop management on the phone. Several files are shared and
branch on `AppRole` or `AppTouch.isPhone` — and note that **`MobileController`
is not registered on the desktop**, so any shared widget reaching for it must do
so behind a role check. That is the single easiest way to crash the Windows or
Linux build from a mobile-only change.

---

## 8. What is deliberately not built yet

The architecture leaves room for these; the UI does not offer them.

- **Granting access from the desktop.** `PairingManager.redeem` takes a
  `LibraryGrant` and the whole path downstream of it is built and tested — the
  pairing reply, the `403`, the phone's gating of its own download buttons and
  of streaming. What is missing is only the screen where somebody chooses
  something other than the `LibraryGrant.full` default.
- **A library that is actually somebody else's.** Nothing ever writes
  `LibraryKind.sharedLibrary`: `PairedDevice.kind` defaults to `myComputer` and
  the wire carries no kind. So the person glyph and the "somebody else's
  library" wording are reachable in the model and not yet in the app. They are
  written because the alternative — discovering the assumption everywhere at
  once, later — is the thing this refactor existed to prevent.
- **Connecting to a library that is not on the LAN.** Discovery is a UDP beacon
  with an HTTP subnet sweep behind it, and both assume one network.
- **Per-library artist-profile attribution.** Profiles carry no source, so
  pruning is disabled whenever more than one library is connected.
- **Playlists.** There is no playlist table; §12's "Download playlist" is
  vocabulary waiting for a feature.
