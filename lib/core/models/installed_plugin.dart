/// A plugin the user has imported, as the database records it.
///
/// Mirrors [PairedDevice] in shape: a plain, immutable record of what was
/// installed, kept apart from whether the plugin is actually running right
/// now — that liveness lives in `PluginManager`'s in-memory maps, not here.
library;

import 'music_library.dart';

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

  /// Whether the manifest declares the `session_capture` capability — the
  /// automatic, host-triggered sign-in flow, as opposed to the manual
  /// cookie/page-id paste every `authentication` plugin already supports.
  bool get supportsSessionCapture => capabilities.contains('session_capture');

  /// The manifest's `session_capture` block, verbatim — `{hosts, capture}` —
  /// or null when the plugin declared none.
  ///
  /// Kept as the raw JSON here for the same reason [secretSettings] is:
  /// nothing outside plugin activation and the settings screen's sign-in
  /// button needs more than the object itself, and
  /// `session_capture_controller.dart` is what actually parses it.
  Map<String, Object?>? get sessionCaptureManifest =>
      manifestJson['session_capture'] as Map<String, Object?>?;

  /// Whether the manifest declares this plugin can hand over something
  /// playable right now.
  bool get isStreamable => _mediaFlag('streamable');

  /// Whether the manifest permits keeping a copy for offline listening.
  ///
  /// Independent of [isStreamable], and the SDK is emphatic that it must stay
  /// that way — a service can allow listening and refuse copies, which is the
  /// common licensing case and is exactly what a shared library already
  /// expresses in this app. See `SwayveAvailability`.
  bool get isDownloadable => _mediaFlag('downloadable');

  /// What this plugin permits, in the same terms every other library in the
  /// app is described by.
  ///
  /// Read off the manifest rather than negotiated, which is the one real
  /// difference from a paired computer's grant: a computer says what it will
  /// allow when it hands out a token, and a plugin declared it when it was
  /// packaged. Neither ever expires — a plugin that should stop working is one
  /// the user disables.
  LibraryGrant get grant =>
      LibraryGrant(allowStreaming: isStreamable, allowDownload: isDownloadable);

  /// The manifest's `secret`-typed settings, verbatim — the one setting kind
  /// the host currently renders anything for. See `plugins_settings_screen.dart`
  /// and `swayve-plugins/docs/permissions.md`'s "`type: "secret"` settings"
  /// section for why: a secret setting's value never travels through the
  /// ordinary settings-read path (`SwayveSettingsView.value`) at all, so the
  /// screen that collects it has to know which settings are secret-shaped
  /// before it can draw a field for one.
  ///
  /// Plain maps rather than a typed model, because nothing outside that one
  /// screen needs more than `id`/`label`/`description` — building a class for
  /// three fields would just be a second name for what one JSON object
  /// already says, and `plugin_bundle.dart`'s structural validation is what
  /// already guarantees every entry here has an `id`, a `type` and a `label`.
  List<Map<String, Object?>> get secretSettings {
    final settings = manifestJson['settings'];
    if (settings is! List<Object?>) return const <Map<String, Object?>>[];
    return [
      for (final entry in settings)
        if (entry is Map<String, Object?> && entry['type'] == 'secret') entry,
    ];
  }

  /// `media.<flag>` from the manifest, or false when the block is absent.
  ///
  /// False is the only safe reading of silence here: a manifest that says
  /// nothing about downloads has not granted them, and defaulting the other
  /// way would put a download button on a catalogue that never agreed to one.
  bool _mediaFlag(String flag) {
    final media = manifestJson['media'];
    return media is Map<String, Object?> && media[flag] == true;
  }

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
