import 'sync_status.dart';
import 'track.dart';

/// What kind of thing is serving the music.
///
/// The distinction exists so that "a library" never silently means "my
/// computer". A phone can reach music that belongs to somebody else, and the
/// day it does, nothing in the app should have to be rewritten to stop calling
/// that person's machine *yours*.
///
/// The three cases differ in what the interface may promise, not in how the
/// bytes arrive:
///
/// * [thisDevice] is the only one that survives everything being switched off.
/// * [myComputer] is a machine this person owns — the phone may assume it will
///   be allowed to take copies, and that its music is theirs to manage.
/// * [sharedLibrary] is somebody else's. What it permits is *its* decision, and
///   the phone reads that decision off the grant rather than assuming it.
enum LibraryKind {
  /// The phone itself. Not paired, not reachable-or-not, never offline.
  thisDevice,

  /// A computer belonging to the person holding the phone.
  myComputer,

  /// A library somebody else has given this player access to.
  sharedLibrary,

  /// A service reached through an installed plugin.
  ///
  /// The fourth case rather than a flag on the other three, because it differs
  /// from all of them in the same way they differ from each other: whose music
  /// it is. It is not this phone's, not a machine in the house, and not a
  /// person who let you in — it is a catalogue somebody else runs, reached
  /// through a plugin the user chose to install, and what it permits is the
  /// plugin manifest's answer rather than a grant negotiated over the network.
  ///
  /// Everything else about it is deliberately ordinary. It has a name, a size,
  /// a state and a grant; its songs stream, are listed, are liked and — where
  /// the manifest allows it — are downloaded, through exactly the machinery
  /// every other library's songs already go through.
  pluginSource;

  /// Whether music from here can go missing when a machine sleeps.
  ///
  /// False only for [thisDevice], and that is the whole promise the product is
  /// built around — so it is asked as a question about the library rather than
  /// re-derived from a link state at every call site.
  bool get isAlwaysReachable => this == LibraryKind.thisDevice;

  /// Whether this library is somebody else's.
  ///
  /// A plugin's catalogue is not counted here, and the distinction is worth
  /// keeping: this asks whether a *person* let you in, which is the question
  /// behind every sentence in the app that names them. A streaming service is
  /// somebody else's in the legal sense and nobody's in the social one.
  bool get isSomeoneElses => this == LibraryKind.sharedLibrary;

  /// Whether this library is a plugin's catalogue.
  bool get isPlugin => this == LibraryKind.pluginSource;

  static LibraryKind fromName(String? name) => switch (name) {
        'thisDevice' => LibraryKind.thisDevice,
        'sharedLibrary' => LibraryKind.sharedLibrary,
        'pluginSource' => LibraryKind.pluginSource,
        // Anything unrecognised — including a row written before this column
        // existed — is a computer this person owns, because until sharing
        // existed that is the only thing a pairing could have been.
        _ => LibraryKind.myComputer,
      };
}

/// What a library allows this player to do with its music.
///
/// Separate from [LibraryKind] because the two answer different questions:
/// *whose* the music is, and *what* may be done with it. A friend might allow
/// streaming and refuse downloads; a home server might allow everything for a
/// week and then stop. Folding either of those into the kind would mean the
/// interface reading ownership when it wanted to know about permission.
///
/// The defaults are deliberately total. A grant that arrives from a computer
/// too old to send one has to mean exactly what that computer already does —
/// serve everything to anybody holding a valid token — or upgrading the phone
/// would silently take away downloads that worked yesterday.
class LibraryGrant {
  const LibraryGrant({
    this.allowStreaming = true,
    this.allowDownload = true,
    this.expiresAt,
  });

  /// Everything, forever. What a person's own computer gives their own phone.
  static const full = LibraryGrant();

  /// Listen, but do not keep. The shape a shared library most often takes.
  static const streamOnly = LibraryGrant(allowDownload: false);

  /// Whether the phone may play this library's music over the network.
  final bool allowStreaming;

  /// Whether the phone may take a permanent copy of it.
  final bool allowDownload;

  /// When access lapses. Null means it does not.
  final DateTime? expiresAt;

  /// Whether access was granted without an end date.
  bool get isPermanent => expiresAt == null;

  /// Whether the grant has run out.
  ///
  /// Takes [now] so that the check is testable without waiting a week, and so
  /// that a list of libraries can be resolved against a single instant rather
  /// than against a clock that moves between rows.
  bool hasExpired({DateTime? now}) {
    final ends = expiresAt;
    if (ends == null) return false;
    return !(now ?? DateTime.now()).isBefore(ends);
  }

  /// Whether this grant still permits anything at all.
  bool isLive({DateTime? now}) =>
      !hasExpired(now: now) && (allowStreaming || allowDownload);

  /// Whether a copy may be taken right now — permission *and* time.
  ///
  /// The one method the download machinery asks. Written as a single question
  /// because "may I download this" that forgets to check the expiry is the bug
  /// this class exists to make hard to write.
  bool allowsDownloadNow({DateTime? now}) =>
      allowDownload && !hasExpired(now: now);

  /// Whether the library may be streamed right now.
  bool allowsStreamingNow({DateTime? now}) =>
      allowStreaming && !hasExpired(now: now);

  LibraryGrant copyWith({
    bool? allowStreaming,
    bool? allowDownload,
    DateTime? expiresAt,
    bool clearExpiry = false,
  }) {
    return LibraryGrant(
      allowStreaming: allowStreaming ?? this.allowStreaming,
      allowDownload: allowDownload ?? this.allowDownload,
      expiresAt: clearExpiry ? null : (expiresAt ?? this.expiresAt),
    );
  }

  /// The wire form, sent by a computer when it hands out a token.
  Map<String, Object?> toJson() => {
        'stream': allowStreaming,
        'download': allowDownload,
        if (expiresAt != null) 'expiresAt': expiresAt!.millisecondsSinceEpoch,
      };

  /// Reads a grant off the wire, defaulting to [full].
  ///
  /// Null in, [full] out — see the class comment. A computer that predates
  /// grants sends nothing, and nothing has to keep meaning "everything".
  static LibraryGrant fromJson(Object? json) {
    if (json is! Map) return full;
    final expiry = json['expiresAt'];
    return LibraryGrant(
      allowStreaming: json['stream'] as bool? ?? true,
      allowDownload: json['download'] as bool? ?? true,
      expiresAt: expiry is num
          ? DateTime.fromMillisecondsSinceEpoch(expiry.toInt())
          : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is LibraryGrant &&
      other.allowStreaming == allowStreaming &&
      other.allowDownload == allowDownload &&
      other.expiresAt == expiresAt;

  @override
  int get hashCode => Object.hash(allowStreaming, allowDownload, expiresAt);
}

/// A source of music this player is allowed to listen to.
///
/// The product concept, as distinct from [PairedDevice], which is the network
/// credential underneath one. A `PairedDevice` is a host, a port and a bearer
/// token; a [MusicLibrary] is the thing a person points at and says "play
/// something from there" — and one of them is the phone itself, which has no
/// host, no port and no token at all.
///
/// Composed rather than stored. Three of its fields are facts on disk (the
/// name, the kind, the grant), one is a count the phone caches so a library can
/// still describe itself while its computer is asleep, and one — [link] — is
/// true only for as long as it takes somebody to walk out of the house. Writing
/// the last one down would mean a library that claims to be connected every
/// time the app cold-starts.
class MusicLibrary {
  const MusicLibrary({
    required this.id,
    required this.name,
    required this.kind,
    required this.trackCount,
    this.grant = LibraryGrant.full,
    this.link = LinkState.offline,
    this.addedAt,
    this.lastConnectedAt,
    this.hidden = false,
  });

  /// The id the phone's own library answers to.
  ///
  /// A constant rather than the device identity, because this string is a
  /// *slot* in a list of libraries and not a machine on the network. Nothing
  /// looks it up in the devices table, and nothing should be able to.
  static const thisDeviceId = 'this-device';

  /// A plugin's catalogue, as a library like any other.
  ///
  /// [id] is [Track.originForPlugin], the same string its songs carry — which
  /// is what lets Explore's source grouping, the library detail page and the
  /// download machinery find it without any of them learning that plugins
  /// exist.
  ///
  /// Always [LinkState.connected]: an enabled plugin is reachable by
  /// definition — there is no machine to be asleep — and whether any given
  /// request succeeds is a fact about the network, which every library in this
  /// list already discovers the same way. What the plugin *permits* is a
  /// separate question and is carried on [grant], read off its manifest.
  factory MusicLibrary.forPlugin({
    required String pluginId,
    required String name,
    required int trackCount,
    required LibraryGrant grant,
    DateTime? addedAt,
  }) {
    return MusicLibrary(
      id: Track.originForPlugin(pluginId),
      name: name,
      kind: LibraryKind.pluginSource,
      grant: grant,
      trackCount: trackCount,
      link: LinkState.connected,
      addedAt: addedAt,
    );
  }

  /// The phone's own downloaded music, as a library like any other.
  ///
  /// Exists so that Explore can list one uniform set of sources instead of a
  /// special case above a loop. It is always reachable, always permits
  /// everything, and is the only library in the list that does not go away.
  factory MusicLibrary.onThisDevice({
    required String name,
    required int trackCount,
  }) {
    return MusicLibrary(
      id: thisDeviceId,
      name: name,
      kind: LibraryKind.thisDevice,
      trackCount: trackCount,
      link: LinkState.connected,
    );
  }

  /// Stable identifier. For a paired machine this is its device id.
  final String id;

  /// What a person calls it: "Sean's PC", "Home Server", "This iPhone".
  final String name;

  final LibraryKind kind;

  /// What this player may do with the music here.
  final LibraryGrant grant;

  /// How many songs this library holds.
  ///
  /// Cached deliberately, and read from the phone's own mirror rather than
  /// asked for over the network. Explore has to be able to say "724 songs" for
  /// a computer that is currently asleep — a source that forgets its own size
  /// the moment it goes offline reads as broken rather than as away.
  final int trackCount;

  /// Whether it can be reached this second.
  final LinkState link;

  /// When this library was first connected. Null for [thisDevice].
  final DateTime? addedAt;

  /// When it was last answering. What "Last connected 2 hours ago" reads.
  final DateTime? lastConnectedAt;

  /// Whether this library's music is being kept out of the browsing lists.
  ///
  /// Not a kind of unavailability, and the two must never be folded together.
  /// Offline is something that happened *to* a library — the machine went to
  /// sleep, and the music comes back when it wakes. Hidden is a decision made
  /// *about* one: it is still reachable, its songs still stream, anything
  /// downloaded from it still plays, and what changed is only how much of
  /// somebody else's shelf is mixed into the lists you browse.
  ///
  /// Which is why hiding never touches [isReachable], [canStream] or
  /// [canDownload]. A hidden library reached through a liked song plays exactly
  /// as it did before it was hidden, and a hidden library that then goes to
  /// sleep is described as offline, because that is what it is.
  final bool hidden;

  /// Whether music can be played from here right now.
  bool get isReachable =>
      kind.isAlwaysReachable || link == LinkState.connected;

  /// Whether this is the phone's own music.
  bool get isOnThisDevice => kind == LibraryKind.thisDevice;

  /// Whether this library is a plugin's catalogue.
  bool get isPluginLibrary => kind.isPlugin;

  /// The plugin behind this library, or null when no plugin is.
  String? get pluginId => kind.isPlugin
      ? id.substring(Track.pluginOriginPrefix.length)
      : null;

  /// Whether the phone is currently looking for it.
  bool get isSearching => link == LinkState.searching;

  /// Whether this library needs one side or the other updated before it will
  /// serve anything.
  bool get needsUpdate => link == LinkState.incompatible;

  /// Whether a copy of a song from here may be taken now.
  ///
  /// Both halves of the question: the library has to permit it *and* be
  /// reachable, because nothing can be downloaded from a machine that is
  /// asleep however generous its terms are.
  bool canDownload({DateTime? now}) =>
      isReachable && grant.allowsDownloadNow(now: now);

  /// Whether a song from here may be streamed now.
  bool canStream({DateTime? now}) =>
      !isOnThisDevice && isReachable && grant.allowsStreamingNow(now: now);

  /// The one word this library wears in a list.
  ///
  /// Never colour alone — this is the word that travels beside the dot, and
  /// the reason every state here has one.
  String get statusLabel {
    // Not "on this device", which is what the *count* of downloaded songs is
    // labelled everywhere else. This is the phone's state as a library, and its
    // state is that it is the one source that never stops answering — which is
    // the only interesting thing to say about it in a list of things that come
    // and go.
    if (isOnThisDevice) return 'Always available';
    if (grant.hasExpired()) return 'Access ended';
    return switch (link) {
      LinkState.connected => 'Connected',
      LinkState.searching => 'Looking for it',
      LinkState.incompatible => 'Update needed',
      LinkState.offline => 'Offline',
      LinkState.unpaired => LibraryWords.notConnected,
    };
  }

  MusicLibrary copyWith({
    String? name,
    LibraryKind? kind,
    LibraryGrant? grant,
    int? trackCount,
    LinkState? link,
    DateTime? addedAt,
    DateTime? lastConnectedAt,
    bool? hidden,
  }) {
    return MusicLibrary(
      id: id,
      name: name ?? this.name,
      kind: kind ?? this.kind,
      grant: grant ?? this.grant,
      trackCount: trackCount ?? this.trackCount,
      link: link ?? this.link,
      addedAt: addedAt ?? this.addedAt,
      lastConnectedAt: lastConnectedAt ?? this.lastConnectedAt,
      hidden: hidden ?? this.hidden,
    );
  }
}

/// The words the product uses for a library, and for connecting one.
///
/// Fixed here for the same reason [Availability] fixes the words for where a
/// track lives: one state, one sentence, everywhere. Before this, the single
/// flow a new user cannot skip was offered under five different names —
/// "Connect a computer" on Explore and in the libraries list, "Connect a
/// library" from an unplayable track and from Settings, "Connect Library" as
/// the pairing screen's own title, "Connect" in the phone's status chip and
/// "Scan QR code" on the sync screen — all of them arriving at the same place.
/// Five names for one destination reads as five destinations, and a person who
/// has already declined one of them does not recognise the next.
///
/// **"Connect a computer" was also a decision this codebase had already made
/// and reversed.** [PairingScreen]'s own doc records retiring "Connect to your
/// PC" on the grounds that a library is whatever holds the music — the machine
/// in the next room, a box under the stairs, somebody else's laptop for an
/// afternoon — and that nothing may assume the far end belongs to the person
/// holding the phone. "A computer" walks most of that back, and to a stranger
/// being handed the beta it reads as *this app needs a PC I do not have*.
///
/// So the noun is **library** and the flow is **[connect]**. Kept in `core`
/// beside [LinkState] rather than beside [Availability] in the design system,
/// because [MusicLibrary.statusLabel] — which is where "Not connected" is said
/// — is a model getter, and `core` is the layer `design` depends on rather than
/// the other way round.
abstract final class LibraryWords {
  /// The one name for the flow that adds a source of music.
  ///
  /// Used as a row on Explore and in the libraries list, as the pairing
  /// screen's title, as the action on the sync screen's empty state, and as a
  /// menu action from a song whose library is away.
  static const connect = 'Connect a library';

  /// The same flow where only a verb fits — the phone's status chip, which is
  /// a dot and a word in the corner of a page header and would need most of
  /// that header to say the whole phrase. Derived from [connect] rather than
  /// invented beside it: it is the same sentence with the object dropped
  /// because the surrounding chrome already supplies it.
  static const connectShort = 'Connect';

  /// The screen that lists them, and the word Home uses to point at it.
  ///
  /// Home used to count "SOURCES" and send people to a screen headed
  /// "Libraries", which is two names for one set of things about two
  /// centimetres apart.
  static const libraries = 'Libraries';

  /// The noun, for [pluralize]. English does not get the plural right by
  /// adding an s, so both halves are stated.
  static const noun = 'library';
  static const nounPlural = 'libraries';

  /// Nothing has been connected yet.
  ///
  /// Never "Not paired". Pairing is the mechanism; connecting is what a person
  /// did, and the two words were being used for the same [LinkState] on two
  /// screens one tap apart.
  static const notConnected = 'Not connected';

  const LibraryWords._();
}

/// How long access to a shared library lasts, as a person chooses it.
///
/// The interface offers durations, not timestamps, so this maps between the
/// two. Kept beside the grant rather than in a settings screen because the
/// desktop will need exactly the same list when it starts handing access out.
enum LibraryAccessWindow {
  always(null, 'Always'),
  day(Duration(hours: 24), '24 hours'),
  week(Duration(days: 7), '7 days');

  const LibraryAccessWindow(this.duration, this.label);

  final Duration? duration;
  final String label;

  /// The instant a grant made now would lapse. Null for [always].
  DateTime? expiryFrom(DateTime start) {
    final span = duration;
    return span == null ? null : start.add(span);
  }
}
