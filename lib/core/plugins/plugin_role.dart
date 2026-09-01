import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import '../models/installed_plugin.dart';

/// What a plugin is *for*, as distinct from what it can do.
///
/// Every extension in this app is a plugin — one bundle, one manifest, one
/// permission grant, one switch. But two very different things arrive through
/// that door, and calling both of them "plugin" in the interface hides the
/// distinction a person actually reasons about when deciding whether to
/// install one:
///
/// * A **source** brings music. It has a catalogue, or a signed-in library,
///   or something to stream, and the app has more music in it afterwards.
///   Removing one takes music away.
/// * An **add-on** brings nothing to play. It answers about music that is
///   already there — the moving cover behind the record, the lyrics, the
///   artwork, the scrobble — and it is expected to answer for tracks it did
///   not publish and could not play. Removing one leaves the library intact
///   and the app plainer.
///
/// The consequences differ in the way that matters at install time: a source
/// is trusted with what you listen to and where it comes from, an add-on is
/// trusted only to decorate it. That is worth two headings in a list.
enum PluginRole {
  /// Brings music into the app. See [PluginRole].
  source,

  /// Adds to music already in the app. See [PluginRole].
  addon;

  /// The plural heading this role is listed under.
  String get sectionTitle => switch (this) {
    PluginRole.source => 'Sources',
    PluginRole.addon => 'Add-ons',
  };
}

/// The capabilities that make a plugin a [PluginRole.source].
///
/// Deliberately the three that mean "there is music here that was not here
/// before", and nothing else:
///
/// * [SwayveCapability.streaming] — it can hand back something playable.
/// * [SwayveCapability.catalog] — it has a catalogue to browse.
/// * [SwayveCapability.personalLibrary] — it has an account whose library
///   becomes readable.
///
/// [SwayveCapability.search] is pointedly absent. Searching is a door onto a
/// catalogue, not a catalogue: a plugin that can only search has nothing to
/// give back that the host can play or browse, and one that has a catalogue
/// declares `catalog` anyway. Making `search` count would promote a metadata
/// look-up service into a music source on the strength of having a query box.
///
/// [SwayveCapability.radio] is absent for a narrower reason: a station is
/// minted from a seed the host already has, so a radio provider extends
/// something already playing rather than bringing a body of music with it.
/// In practice it never appears alone — the services that have a recommender
/// are the ones with a catalogue behind it — so this changes nothing today
/// and stays honest if it ever does.
const Set<SwayveCapability> kSourceCapabilities = <SwayveCapability>{
  SwayveCapability.streaming,
  SwayveCapability.catalog,
  SwayveCapability.personalLibrary,
};

/// The role implied by [capabilities], given in wire spelling.
///
/// Derived rather than declared, which is the whole point of it. A manifest
/// field saying "I am an add-on" is a claim that can be wrong — a plugin
/// could declare `streaming` and call itself an add-on, and the list would
/// then file a music source under the heading that means "this cannot reach
/// your playback". Reading it off the capabilities makes the label a
/// restatement of what the plugin is already permitted to do, so the two
/// cannot drift apart and there is nothing extra for a plugin author to keep
/// in sync.
///
/// A plugin that declared nothing at all is an [PluginRole.addon]: it brings
/// no music, which is exactly what the heading says.
PluginRole pluginRoleOf(Iterable<String> capabilities) {
  final Set<String> declared = capabilities.toSet();
  for (final SwayveCapability capability in kSourceCapabilities) {
    if (declared.contains(capability.wireName)) return PluginRole.source;
  }
  return PluginRole.addon;
}

/// The role of an installed plugin, read off its stored manifest.
extension InstalledPluginRole on InstalledPlugin {
  /// Whether this brings music, or adds to music already here.
  ///
  /// Off the manifest rather than the running instance, for the same reason
  /// `PluginManager.declaresCapability` is: what a plugin *is* was written
  /// down when it was packaged, and a switched-off add-on is still an add-on.
  PluginRole get role => pluginRoleOf(capabilities);
}
