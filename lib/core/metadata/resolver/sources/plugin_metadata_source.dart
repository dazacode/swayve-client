/// Running plugins as metadata sources — one [PluginMetadataSource] per
/// plugin that registered a `metadataSearch` provider, and the URL-routing
/// logic behind the spec's "paste a link" fallback (§15-17).
///
/// This is what actually fixes the beta regression case: MusicBrainz has
/// nothing for "Bloom (Extended Intro Mix)", and a plugin that indexes
/// YouTube's uploads does.
library;

import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart' as sdk;

import '../../../models/installed_plugin.dart';
import '../../../plugins/plugin_manager.dart';
import '../metadata_candidate.dart';
import '../metadata_query.dart';
import '../metadata_resolver_source.dart';

/// One running plugin, offered to [MetadataResolver] as a source.
///
/// Constructed per plugin rather than as one source fanning out to all of
/// them, so the §18 progress UI can report "✓ YouTube Music" and
/// "• Searching SoundCloud..." individually instead of one aggregate
/// "plugins" line — the same reason [LocalLibrarySource] and
/// [MusicBrainzSource] are each one instance for one origin.
class PluginMetadataSource implements MetadataResolverSource {
  const PluginMetadataSource({
    required this.pluginId,
    required this.displayName,
    required this.provider,
  });

  final String pluginId;
  @override
  final String displayName;
  final sdk.SwayveMetadataSearchProvider provider;

  @override
  String get sourceId => pluginId;

  @override
  Future<List<MetadataCandidate>> search(MetadataQuery query) async {
    final found = await provider
        .searchTrack(_toSdkQuery(query))
        .timeout(sdk.SwayveTimeouts.operation);
    return [for (final candidate in found) _fromSdkCandidate(candidate, sourceId: pluginId)];
  }
}

/// Every running plugin's `metadataSearch` provider, one [PluginMetadataSource]
/// each, in [PluginManager.active] order.
///
/// A plugin that never declared the capability contributes nothing here —
/// there is no fallback to the older `metadata`/`enrichTrack` capability,
/// because that contract enriches a track the plugin already recognises by
/// its own id and has no meaning for an arbitrary local file with no such
/// id (see the plan's note on this).
List<PluginMetadataSource> pluginMetadataSources(PluginManager plugins) => [
      for (final entry in plugins.active)
        for (final provider in entry.context.registeredMetadataSearchProviders)
          PluginMetadataSource(
            pluginId: entry.plugin.id,
            displayName: plugins.nameFor(entry.plugin.id),
            provider: provider,
          ),
    ];

/// How a pasted URL was routed, for the §15-17 "paste a link" fallback.
sealed class MetadataUrlResolution {
  const MetadataUrlResolution();
}

/// A running, capable plugin recognised the URL and found something.
class MetadataUrlFound extends MetadataUrlResolution {
  const MetadataUrlFound(this.candidate, this.pluginId);
  final MetadataCandidate candidate;
  final String pluginId;
}

/// A running, capable plugin recognised the URL but had nothing for it.
class MetadataUrlEmpty extends MetadataUrlResolution {
  const MetadataUrlEmpty();
}

/// An installed-but-not-running plugin declares this host — §17's "this
/// link requires the X plugin" case.
class MetadataUrlNeedsPlugin extends MetadataUrlResolution {
  const MetadataUrlNeedsPlugin(this.pluginId, this.pluginName);
  final String pluginId;
  final String pluginName;
}

/// No installed plugin, running or not, claims this host at all.
class MetadataUrlNotRecognized extends MetadataUrlResolution {
  const MetadataUrlNotRecognized();
}

/// Routes [url] to whichever plugin declared it in `source.supportedHosts`.
///
/// Checked against running plugins first — only a running plugin can
/// actually answer — then against every other installed plugin so a URL
/// recognized by a plugin somebody merely switched off gets the §17
/// "needs this plugin" message rather than an indistinguishable "not
/// found".
Future<MetadataUrlResolution> resolveMetadataUrl(
  Uri url,
  PluginManager plugins,
) async {
  final host = url.host.toLowerCase();

  for (final entry in plugins.active) {
    final source = plugins.sourceFor(entry.plugin.id);
    if (source == null || !source.supportedHosts.contains(host)) continue;

    for (final provider in entry.context.registeredMetadataSearchProviders) {
      final found = await provider.resolveUrl(url).timeout(sdk.SwayveTimeouts.operation);
      if (found != null) {
        return MetadataUrlFound(
          _fromSdkCandidate(found, sourceId: entry.plugin.id),
          entry.plugin.id,
        );
      }
    }
    return const MetadataUrlEmpty();
  }

  for (final record in plugins.installed) {
    if (plugins.isActive(record.id)) continue;
    if (_supportedHostsOf(plugins, record).contains(host)) {
      return MetadataUrlNeedsPlugin(record.id, record.name);
    }
  }

  return const MetadataUrlNotRecognized();
}

Set<String> _supportedHostsOf(PluginManager plugins, InstalledPlugin record) =>
    plugins.sourceFor(record.id)?.supportedHosts ?? const {};

sdk.SwayveMetadataQuery _toSdkQuery(MetadataQuery query) => sdk.SwayveMetadataQuery(
      title: query.title,
      artists: query.artists,
      album: query.album,
      year: query.year,
      duration: query.duration,
      trackNumber: query.trackNumber,
      discNumber: query.discNumber,
      isrc: query.isrc,
      sourceUrl: query.sourceUrl,
      providerId: query.providerId,
    );

MetadataCandidate _fromSdkCandidate(
  sdk.SwayveMetadataCandidate candidate, {
  required String sourceId,
}) =>
    MetadataCandidate(
      sourceId: sourceId,
      providerItemId: candidate.providerItemId,
      title: candidate.title,
      artists: candidate.artists,
      album: candidate.album,
      year: candidate.year,
      duration: candidate.duration,
      artwork: candidate.artwork,
      isrc: candidate.isrc,
      sourceUrl: candidate.sourceUrl,
      providerData: candidate.extra,
    );
