/// Which plugins this build of Swayve actually has compiled code for.
///
/// A `.swayveplugin` bundle can verify perfectly and still not be importable
/// on this build: `runtime: compiled` plugins ship as Dart code linked into
/// the app at build time, and this build only understands the plugins it was
/// compiled against.
///
/// That list is not maintained here. Depending on each first-party plugin
/// package directly — one more `path:`/git dependency and one more import per
/// plugin — does not scale past one plugin, and re-couples this app to every
/// plugin's implementation the way the platform's own architecture forbids
/// (see `swayve-plugins/docs/architecture.md`). Instead this app depends on
/// exactly one thing, `package:swayve_plugin_registry`, which is the single
/// place the swayve-plugins platform maintains its first-party catalogue.
/// Adding a second first-party plugin there does not require touching this
/// file, this app's `pubspec.yaml`, or anything else in this repository.
library;

import 'package:swayve_plugin_registry/swayve_plugin_registry.dart'
    as plugin_registry;
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

/// Maps a manifest's `id` to the factory that builds a running instance.
///
/// `PluginManager.importFromFile` looks a verified manifest's id up here
/// after compatibility checks pass; an id with no entry means this build has
/// nothing to activate, which is reported to the user rather than treated as
/// an error in the bundle itself.
const Map<String, SwayvePluginFactory> kCompiledPluginFactories =
    plugin_registry.firstPartyCompiledPlugins;
