/// The narrow view of the plugins that a federated search actually needs.
///
/// `SearchCoordinator` needs three things from the plugin layer: what each
/// plugin says it can answer, a way to send one query to a chosen subset of
/// them, and a way to be told — per plugin, as each finishes — whether that
/// one worked. It does not need catalogues, artwork, playback resolution,
/// album listings or any of the rest of `PluginCatalog`, and depending on the
/// whole of that class to get those three things would mean the coordinator
/// could not be exercised without a database, a temporary directory and a
/// running plugin host.
///
/// So this file declares what the search wants and **imports nothing from the
/// plugin layer at all**. The adapter that satisfies it over the real
/// catalogue lives next door in `plugin_catalog_gateway.dart`; the dependency
/// therefore points from the plugins towards the search rather than the other
/// way round, which is what keeps every test in this area — and every screen
/// that only reads results — clear of the plugin host's own dependencies.
library;

import 'search_model.dart';

/// What one plugin declared about answering searches.
///
/// Read off a manifest rather than negotiated, and **every field degrades**. A
/// manifest that says nothing about icons, content types or availability is
/// not broken and is not an error: it is the ordinary shape of a plugin
/// written before those keys existed, and it has to keep working. So an absent
/// icon is null and the host draws its generic source mark, an absent
/// content-type list is read as the songs and uploads this app actually asks a
/// plugin for, and an absent availability is [SourceAvailability.ready] —
/// which is what an enabled, running plugin is.
class PluginSearchAbility {
  const PluginSearchAbility({
    required this.pluginId,
    required this.name,
    required this.canSearch,
    required this.contentTypes,
    required this.availability,
    this.iconName,
  });

  final String pluginId;

  /// What the person calls it. Never the reverse-DNS id.
  final String name;

  /// Whether a text query means anything to it — that is, whether it
  /// registered a search provider at all. A plugin can publish a chart without
  /// being searchable, and asking one that cannot search is a round trip that
  /// always returns nothing.
  final bool canSearch;

  final Set<SearchContentType> contentTypes;
  final SourceAvailability availability;

  /// A plugin-declared icon, as a name the host resolves to a glyph, or null
  /// when the manifest ships none.
  final String? iconName;
}

/// The content types a plugin is taken to answer when its manifest is silent.
///
/// Songs and uploads, and deliberately not albums or artists. This app derives
/// both of those from the songs it holds — `PluginCatalog` asks a provider for
/// tracks and nothing else, and says why — so claiming a silent plugin answers
/// album queries would put a filter chip on screen that selects an empty
/// result every time.
const defaultPluginContentTypes = <SearchContentType>{
  SearchContentType.songs,
  SearchContentType.videos,
};

/// Where a query goes when it has to leave this device.
abstract class PluginSearchGateway {
  /// What every running plugin declared. Empty when none is.
  List<PluginSearchAbility> get abilities;

  /// What [pluginId] declared, or null when no such plugin is running.
  PluginSearchAbility? abilityFor(String pluginId);

  /// Asks [pluginIds] about [text], and hands back one future per plugin.
  ///
  /// One future *each*, rather than one for the batch, and that shape is the
  /// whole point of this method. Sources answer at wildly different speeds, and
  /// a caller holding a single aggregate future has no way to show the fast
  /// one's results before the slow one has finished — which is the behaviour
  /// [UnifiedSearchResults.isSettled] exists to make unnecessary.
  ///
  /// Each future completes with null when that plugin answered, or with a
  /// sentence worth showing somebody when it could not. It must not complete
  /// with an error: a plugin that fails is a fact to report, not an exception
  /// to propagate, and a search that threw because one service was down would
  /// be exactly the "a broken plugin breaks Swayve" failure the plugin host is
  /// built to prevent.
  ///
  /// The results themselves are not returned. They go where a plugin's results
  /// have always gone — into the track table, through `LibraryStore` — so that
  /// they are ranked, grouped, hearted and played by the same code as every
  /// other song.
  Map<String, Future<String?>> ask(String text, Set<String> pluginIds);
}
