/// [PluginSearchGateway] over the real [PluginCatalog].
///
/// A file of its own rather than a class beside the interface, so that
/// [PluginSearchGateway] — and therefore `SearchCoordinator`, and therefore
/// every test about ranking, deduplication and incremental publication — never
/// imports the plugin host. Only the composition root imports this one.
library;

import '../diagnostics/log.dart';
import '../diagnostics/log_event.dart';
import '../plugins/plugin_catalog.dart';
import 'plugin_search_gateway.dart';

class PluginCatalogGateway implements PluginSearchGateway {
  const PluginCatalogGateway(this._catalog);

  final PluginCatalog _catalog;

  @override
  List<PluginSearchAbility> get abilities => _catalog.searchAbilities;

  @override
  PluginSearchAbility? abilityFor(String pluginId) =>
      _catalog.searchAbilityFor(pluginId);

  /// Asks the catalogue once and hands every plugin's future the same answer.
  ///
  /// The catalogue searches its plugins concurrently and settles them into one
  /// outcome, and it keeps a single search generation for doing so — so asking
  /// it once per plugin would have each call invalidate the one before it and
  /// every result but the last would be discarded as stale. Rather than reach
  /// into that, this fans one call back out: every plugin's future completes at
  /// the same moment, carrying its own failure or none.
  ///
  /// That means the production path publishes twice per query — the local
  /// results immediately, then everything when the services settle — rather
  /// than once per service. The coordinator does not know or care: it awaits
  /// the futures it is given and publishes as they land, so making the
  /// catalogue answer per plugin later is a change here and nowhere else.
  @override
  Map<String, Future<String?>> ask(String text, Set<String> pluginIds) {
    if (pluginIds.isEmpty) return const {};

    final outcome = _catalog.search(text, within: pluginIds);
    return {
      for (final id in pluginIds)
        id: outcome.then<String?>(
          (result) {
            for (final failure in result.failures) {
              if (failure.pluginId == id) return failure.message;
            }
            return null;
          },
          onError: (Object error, StackTrace stack) {
            // Every plugin's own failure is already inside the outcome; this is
            // the host itself falling over, which is not something to hand a
            // reader a stack trace for.
            //
            // Logged rather than only replaced, and that is the half this was
            // missing. A plugin that fails says so through `PluginFailure`, and
            // that path records itself; this branch is the catalogue *as a
            // whole* throwing, which is both rarer and more serious — and it was
            // reaching the reader as one calm sentence and reaching nobody else
            // at all. One search showing "That source could not be reached" for
            // every installed plugin at once is a host fault wearing a plugin's
            // clothes, and this line is what tells the difference afterwards.
            Log.error(
              LogSubsystem.search,
              'Catalogue search failed for every source at once',
              data: {'sources': pluginIds.length},
              error: error,
              stack: stack,
            );
            return 'That source could not be reached.';
          },
        ),
    };
  }
}
