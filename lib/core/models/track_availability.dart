import 'track.dart';

/// What this device can actually do with a song's audio, right now.
///
/// Distinct from [SyncState], and the difference is the whole point of this
/// file. [SyncState] is a fact about storage — is the file here, is it coming,
/// did the last attempt fail — and it is written to the database. This is a
/// fact about *this moment*: it folds in whether the device holding the audio
/// happens to be reachable, which no column can answer because it stops being
/// true the moment somebody walks out of the house.
///
/// Three states rather than two, because "not on this phone" stopped being one
/// thing when a phone could be paired with more than one computer. A song on a
/// computer that is awake on the same Wi‑Fi can be played this second; the same
/// song, with that computer asleep, cannot be played at all. Drawing both the
/// same way would either promise playback the app cannot deliver or hide music
/// that is sitting there ready to stream.
enum TrackAvailability {
  /// Held on this device. Plays with everything else in the world switched off,
  /// which is the promise the product is built around.
  onDevice,

  /// Not here, but the library that holds it is connected — so it plays, over
  /// the network, starting now.
  streamable,

  /// Not here, and the library that holds it cannot be reached. Nothing can be
  /// done about this from the phone except go back within range of the library
  /// the music is in. Not an error: a library that is away is the ordinary
  /// state of a computer somebody has walked out on (§11).
  unavailable;

  /// Whether pressing play on this song would produce sound.
  bool get isPlayable => this != TrackAvailability.unavailable;

  /// Whether the phone hides this song unless it has been asked not to.
  ///
  /// Exactly the songs that cannot be played. A streamable song is a song you
  /// can press play on and hear, so it is listed like any other — pairing a
  /// computer is what makes its library available, and hiding what you had just
  /// connected would make the connection look like it had not worked.
  ///
  /// What that leaves hidden is the music this device genuinely cannot produce
  /// right now, and the setting under `SettingKeys.showHiddenTracks` is the
  /// choice between a library of things that work and a library that is
  /// complete. Off, nothing in a list is inert; on, the unreachable songs
  /// appear greyed out and say which machine to go back to.
  bool get isHidden => this == TrackAvailability.unavailable;
}

/// Where one song's audio is, and what that means for playing it.
///
/// Carries the device's *name* rather than its id, because everything this
/// object exists to do ends in a sentence somebody reads: "Reconnect to
/// Studio PC to play this." An id in that sentence would be useless, and
/// looking the name up at every call site would put the device registry in
/// front of every row of every list.
class TrackStanding {
  const TrackStanding(this.availability, {this.deviceName});

  /// What this device is holding, when it is holding it.
  static const here = TrackStanding(TrackAvailability.onDevice);

  final TrackAvailability availability;

  /// What the device holding the audio is called, when the audio is not here.
  ///
  /// Null when it is here, and also null when the track names a device this
  /// phone is no longer paired with — a computer that was disconnected while
  /// its songs were still listed. There is a name for that state in the
  /// interface and it is not a device name, so this stays empty rather than
  /// inventing one.
  final String? deviceName;

  bool get isPlayable => availability.isPlayable;
  bool get isHidden => availability.isHidden;
  bool get isOnDevice => availability == TrackAvailability.onDevice;
  bool get isStreamable => availability == TrackAvailability.streamable;
  bool get isUnavailable => availability == TrackAvailability.unavailable;

  /// Compared by what it says rather than by which call produced it.
  ///
  /// This is composed fresh on every ask — `MobileController.standingFor` reads
  /// the registry and builds one — so under reference equality two identical
  /// answers to the same question compare unequal. That is what makes the
  /// difference between a song row that redraws when its availability changes
  /// and one that redraws every time anything anywhere notifies: a `select`
  /// returning this can only filter out the notifications that changed nothing
  /// if it can tell that nothing changed.
  @override
  bool operator ==(Object other) =>
      other is TrackStanding &&
      other.availability == availability &&
      other.deviceName == deviceName;

  @override
  int get hashCode => Object.hash(availability, deviceName);

  /// The short label a row wears, in the product's own vocabulary.
  ///
  /// None of the three words describes a failure, and that is deliberate
  /// (§11). Music spread across several libraries is *reachable* or it is not,
  /// the same way a record is on the shelf or lent to a friend — so the word
  /// for the third case names where the music is rather than accusing the app
  /// of having lost it. "Not available" read as a fault; "Offline" is a fact
  /// about a library that will be back the moment its machine wakes up.
  String get label => switch (availability) {
        TrackAvailability.onDevice => 'On this device',
        TrackAvailability.streamable => 'Streaming',
        TrackAvailability.unavailable => 'Offline',
      };

  /// Where this song is, and what would bring it within reach — one sentence,
  /// naming the library when we know what it is called.
  ///
  /// Empty for anything playable. The instruction is always *reconnect*, never
  /// "download": the phone cannot download from a library it cannot reach
  /// either, and offering the impossible thing first is how an error message
  /// sends somebody round in a circle.
  ///
  /// Stated as a location rather than as a refusal. "This song is in Sean's
  /// PC" is the same fact as "this song is not available", and only one of the
  /// two leaves somebody knowing what to do about it.
  String get reason {
    if (availability != TrackAvailability.unavailable) return '';
    final where = deviceName;
    if (where == null) {
      return 'This song is in a library this phone is no longer connected to. '
          'Connect it again to listen.';
    }
    return 'This song is on $where, which is not connected right now. '
        'Reconnect to listen.';
  }
}

/// Answers [TrackStanding] for a track.
///
/// A function rather than an interface so that the phone's controller can be
/// the implementation without every screen, list and player having to know that
/// is where the answer comes from — and so the computer, which has no such
/// question to ask, can simply not supply one.
typedef TrackStandingResolver = TrackStanding Function(Track track);

/// The answer on a device that owns its own files: everything is here.
///
/// The computer's, and the fallback anywhere a resolver has not been wired.
TrackStanding ownedLocally(Track track) => TrackStanding.here;
