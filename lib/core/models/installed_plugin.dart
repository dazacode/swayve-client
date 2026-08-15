/// A plugin the user has imported, as the database records it.
///
/// Mirrors [PairedDevice] in shape: a plain, immutable record of what was
/// installed, kept apart from whether the plugin is actually running right
/// now — that liveness lives in `PluginManager`'s in-memory maps, not here.
library;

/// One imported `.swayveplugin` bundle, as a database row.
///
/// [manifestJson] carries the whole parsed manifest — capabilities,
/// permissions, platforms and the rest — so the settings screen can show what
/// a plugin declared without re-opening its bundle.
class InstalledPlugin {
  const InstalledPlugin({
    required this.id,
    required this.name,
    required this.version,
    required this.manifestJson,
    required this.enabled,
    required this.installedAt,
  });

  /// The reverse-DNS plugin id, identical to the manifest's `id`.
  final String id;

  final String name;

  /// The plugin's own version string, as declared in its manifest.
  final String version;

  /// The full parsed `plugin.json`, kept verbatim.
  final Map<String, Object?> manifestJson;

  /// Whether the plugin should be active. Disabling never deletes the row.
  final bool enabled;

  final DateTime installedAt;

  /// The capabilities the manifest declared, in wire spelling.
  List<String> get capabilities =>
      (manifestJson['capabilities'] as List<Object?>?)
          ?.whereType<String>()
          .toList(growable: false) ??
      const <String>[];

  /// The permissions the manifest declared, in wire spelling.
  List<String> get permissions =>
      (manifestJson['permissions'] as List<Object?>?)
          ?.whereType<String>()
          .toList(growable: false) ??
      const <String>[];

  InstalledPlugin copyWith({
    String? name,
    String? version,
    Map<String, Object?>? manifestJson,
    bool? enabled,
    DateTime? installedAt,
  }) {
    return InstalledPlugin(
      id: id,
      name: name ?? this.name,
      version: version ?? this.version,
      manifestJson: manifestJson ?? this.manifestJson,
      enabled: enabled ?? this.enabled,
      installedAt: installedAt ?? this.installedAt,
    );
  }
}
