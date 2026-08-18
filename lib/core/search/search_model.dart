/// The vocabulary of a search that spans everything a person can reach.
///
/// This file is types only — no behaviour, no I/O, no ranking. It exists
/// because searching this app is no longer "filter the track list": a query
/// goes to this phone, to every paired computer that is awake, and to every
/// plugin that declares it can answer, and the results come back as one set
/// with the provenance kept. That is several moving parts, and they need to
/// agree on what a source is, what a query asks for and what an answer looks
/// like before any of them can be written.
///
/// ## The idea the whole thing turns on
///
/// A source is not a special case. This phone is a source. A computer in the
/// next room is a source. A friend's shelf is a source. A plugin reaching a
/// streaming service is a source. They differ in how fast they answer and
/// whether they can answer at all right now, and in nothing else that this
/// layer cares about — which is what lets somebody write a plugin for a
/// service nobody has thought of yet and have it appear in Explore without a
/// line of this app changing.
///
/// The rejected alternative was the obvious one: keep local search as it is
/// and bolt "and also ask the plugins" onto the side. That is roughly what the
/// app did before, and it has a flaw that is invisible until you want source
/// filtering — plugin results were written into the track table and then found
/// by the ordinary library search, so by the time a result existed there was
/// no way to say *which* source to ask. You cannot narrow a search to two
/// sources when the answer arrives already merged.
library;

import '../models/track.dart';

/// Whether a source can answer right now, and why not when it cannot.
///
/// Deliberately not a bool. "Cannot answer" has three causes that a person
/// responds to completely differently: a computer that is asleep will come
/// back on its own, a lapsed pairing needs re-authorising, and a plugin
/// somebody has switched off is doing exactly what it was told. Collapsing all
/// three into `available: false` is what produces an interface that says
/// "unavailable" and leaves somebody with nothing to do about it.
enum SourceAvailability {
  /// Answering now.
  ready('Ready'),

  /// Reachable in principle, not right now — a computer asleep, a phone off
  /// the network. Nothing is wrong and nothing needs doing.
  asleep('Offline'),

  /// Needs the person to do something: re-pair, sign in, grant access again.
  needsAttention('Needs attention'),

  /// Installed and deliberately switched off, or hidden from listings.
  disabled('Off');

  const SourceAvailability(this.label);

  /// How this reads in the interface. On the type rather than in a widget
  /// because four screens show source state and they have drifted apart once
  /// already.
  final String label;

  bool get canAnswer => this == SourceAvailability.ready;
}

/// What a source can be asked for.
///
/// Declared per source rather than assumed, because they genuinely differ: a
/// paired computer holds songs and albums and artists, a video service answers
/// with uploads, and a plugin that only publishes a chart cannot be searched
/// at all. A filter row that offers "Albums" while the only selected source
/// has never heard of an album is an interface lying about what it can do.
enum SearchContentType {
  songs('Songs'),
  albums('Albums'),
  artists('Artists'),
  videos('Videos');

  const SearchContentType(this.label);
  final String label;
}

/// One place a query can be sent.
///
/// Composed by the coordinator from whatever is installed and connected — a
/// device row, a plugin manifest, this phone itself. Nothing in this app writes
/// a source by name.
class SearchSource {
  const SearchSource({
    required this.id,
    required this.name,
    required this.availability,
    required this.contentTypes,
    required this.canSearch,
    this.isThisDevice = false,
    this.pluginId,
    this.iconName,
  });

  /// Matches [Track.originDeviceId] and [MusicLibrary.id], so a result can be
  /// traced back to the thing that produced it without a second lookup.
  final String id;

  /// What the person calls it — *Sean's PC*, *YouTube Music*, *This iPhone*.
  /// Never a device id, never a plugin package name.
  final String name;

  final SourceAvailability availability;

  /// What this source can be asked for. Empty means it publishes a catalogue
  /// but cannot be queried.
  final Set<SearchContentType> contentTypes;

  /// Whether a text query means anything to it. A plugin can publish a chart
  /// without being searchable, and asking one that cannot search is a round
  /// trip that always returns nothing.
  final bool canSearch;

  /// This phone. Ranked first, labelled differently, and never offered as
  /// something to disconnect.
  final bool isThisDevice;

  /// Set when this source is a plugin, so the interface can group plugins
  /// together without inferring it from the name.
  final String? pluginId;

  /// A plugin-declared icon, as a name the host resolves to a glyph. Null
  /// falls back to a generic source mark — a plugin that ships no icon must
  /// still appear, and inventing one for it would be the app deciding what
  /// somebody else's service looks like.
  final String? iconName;

  bool get isPlugin => pluginId != null;

  /// Whether sending [type] to this source could produce anything.
  bool answers(SearchContentType type) =>
      canSearch && availability.canAnswer && contentTypes.contains(type);
}

/// How results should be ordered once they are all in.
enum SearchSort {
  relevance('Relevance'),
  title('Title'),
  artist('Artist'),
  album('Album'),
  duration('Duration');

  const SearchSort(this.label);
  final String label;
}

/// Whether a result has to be playable to be worth showing.
enum AvailabilityFilter {
  any('Any'),

  /// On this phone, or on a source that is awake. Excludes anything that would
  /// need a machine woken up or a network trip that cannot be made.
  playableNow('Playable now'),

  /// Deliberately the other way round — everything this phone is *not*
  /// holding, which is how somebody goes looking for the thing they have not
  /// downloaded yet.
  remote('Remote');

  const AvailabilityFilter(this.label);
  final String label;
}

/// Everything a search is narrowed by, apart from the words themselves.
///
/// One object rather than a dozen parameters threaded through the coordinator,
/// because the interface has to render "what is currently narrowing this" as a
/// row of removable chips, and that is far easier to do honestly when the
/// narrowing is one value that can be diffed against [SearchFilters.none].
class SearchFilters {
  const SearchFilters({
    this.sourceIds,
    this.contentTypes = const {},
    this.availability = AvailabilityFilter.any,
    this.downloadedOnly = false,
    this.includeExplicit = true,
    this.language,
    this.sort = SearchSort.relevance,
  });

  static const none = SearchFilters();

  /// Which sources to ask. **Null means every source**, which is not the same
  /// as the empty set — the empty set is somebody who has deliberately
  /// deselected everything and should be shown nothing rather than everything.
  /// That distinction is the one bug this design is most likely to grow, so it
  /// is a nullable field rather than a set that starts full.
  final Set<String>? sourceIds;

  /// Empty means every type.
  final Set<SearchContentType> contentTypes;

  final AvailabilityFilter availability;
  final bool downloadedOnly;
  final bool includeExplicit;

  /// A BCP-47-ish tag, or null for any. Not an enum, and deliberately: §5 of
  /// the brief asks that no fixed set of languages be baked in, and an enum is
  /// exactly that with extra steps.
  final String? language;

  final SearchSort sort;

  bool get isNarrowed =>
      sourceIds != null ||
      contentTypes.isNotEmpty ||
      availability != AvailabilityFilter.any ||
      downloadedOnly ||
      !includeExplicit ||
      language != null ||
      sort != SearchSort.relevance;

  SearchFilters copyWith({
    Set<String>? sourceIds,
    bool clearSourceIds = false,
    Set<SearchContentType>? contentTypes,
    AvailabilityFilter? availability,
    bool? downloadedOnly,
    bool? includeExplicit,
    String? language,
    bool clearLanguage = false,
    SearchSort? sort,
  }) {
    return SearchFilters(
      sourceIds: clearSourceIds ? null : (sourceIds ?? this.sourceIds),
      contentTypes: contentTypes ?? this.contentTypes,
      availability: availability ?? this.availability,
      downloadedOnly: downloadedOnly ?? this.downloadedOnly,
      includeExplicit: includeExplicit ?? this.includeExplicit,
      language: clearLanguage ? null : (language ?? this.language),
      sort: sort ?? this.sort,
    );
  }
}

/// One song, and every copy of it that exists.
///
/// The point of the type. The same recording can sit on this phone, on a
/// computer upstairs and behind three different services, and before this the
/// search showed all five as five unrelated songs — which is both noise and a
/// lie, because choosing between them is a choice about *where to play from*,
/// not about which song to play.
///
/// [best] is the copy to play if nobody says otherwise, chosen for availability
/// first: a file already on the phone beats a computer that is awake, which
/// beats a service that needs the network. [alternates] are the others, kept so
/// the interface can offer them rather than hide them.
class ResolvedTrack {
  const ResolvedTrack({
    required this.best,
    this.alternates = const [],
    required this.sources,
    required this.score,
  });

  final Track best;

  /// Every other copy, in the same preference order [best] was chosen by.
  final List<Track> alternates;

  /// The sources holding a copy, best first — what the interface renders as
  /// *Available from: On device · Sean's PC · SoundCloud*.
  final List<SearchSource> sources;

  /// How well this matched, before any sort was applied. Kept on the result so
  /// that a re-sort does not have to re-run the match.
  final double score;

  bool get hasAlternates => alternates.isNotEmpty;

  /// Every copy, [best] first.
  List<Track> get allCopies => [best, ...alternates];
}

/// A run of results that came from one source, for the grouped view.
class SourceSection {
  const SourceSection({required this.source, required this.results});

  final SearchSource source;
  final List<ResolvedTrack> results;
}

/// What the whole federated search came back with.
///
/// [isSettled] is the field that stops this being a plain data class. Sources
/// answer at wildly different speeds — the phone is instant, a service is a
/// round trip — and a screen that waited for the slowest before showing the
/// fastest would feel as slow as its slowest source on every search. So results
/// are published as they arrive and this says whether anybody is still talking.
/// A "no matches" headline drawn while a service is still answering is the
/// interface telling somebody their search failed one second before it
/// succeeds.
class UnifiedSearchResults {
  const UnifiedSearchResults({
    this.topResult,
    this.songs = const [],
    this.albums = const [],
    this.artists = const [],
    this.videos = const [],
    this.bySource = const [],
    this.isSettled = true,
    this.stillAnswering = const [],
    this.failures = const {},
  });

  static const empty = UnifiedSearchResults();

  /// The one thing most likely to be what was meant, or null when nothing
  /// stands clearly above the rest. Null rather than "the first song", because
  /// a Top Result that is merely the head of a list teaches people to ignore
  /// the Top Result.
  final ResolvedTrack? topResult;

  final List<ResolvedTrack> songs;
  final List<ResolvedTrack> albums;
  final List<ResolvedTrack> artists;
  final List<ResolvedTrack> videos;

  /// The same songs, grouped under the source that produced them.
  final List<SourceSection> bySource;

  /// False while any source is still answering.
  final bool isSettled;

  /// Which ones, so the interface can name them rather than showing an
  /// anonymous spinner.
  final List<SearchSource> stillAnswering;

  /// What went wrong, per source id. A source that failed is not the same as a
  /// source that answered with nothing, and a search that quietly drops a
  /// failing service leaves somebody believing their music does not exist.
  final Map<String, String> failures;

  bool get isEmpty =>
      topResult == null &&
      songs.isEmpty &&
      albums.isEmpty &&
      artists.isEmpty &&
      videos.isEmpty;

  bool get isNotEmpty => !isEmpty;
}
