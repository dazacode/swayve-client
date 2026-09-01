/// The host's own implementation of `SwayvePluginContext` — everything a
/// running plugin is allowed to touch, permission-gated exactly as the SDK's
/// `SwayvePermissionEnforcement` mixin models it.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart' show MediaType;
import 'package:path/path.dart' as p;
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import '../diagnostics/log.dart';
import '../diagnostics/log_event.dart';

import '../app_info.dart';
import '../services/plugin_secret_store.dart';
import 'plugin_webview_controller.dart';
import 'plugin_webview_controller_desktop.dart';
import 'session_capture_controller.dart';

/// One plugin's view of the host, built by `PluginManager` at activation time
/// and torn down when the plugin is disabled or deleted.
///
/// Facility getters ([http], [storage], [credentials], [webView]) throw
/// `SwayvePermissionDeniedException` synchronously — reading the getter is
/// what throws, exactly as the SDK's contract requires — when the manifest's
/// granted permissions don't cover them.
class PluginHostContext
    with SwayvePermissionEnforcement
    implements SwayvePluginContext {
  PluginHostContext({
    required String pluginId,
    required Set<SwayvePermission> grantedPermissions,
    required Directory storageDir,
    Map<String, Object?>? settings,
    Map<String, Object?>? sessionCaptureManifest,
  }) : _grantedPermissions = grantedPermissions,
       _httpClient = _PluginHttpClient(),
       _storage = _JsonFileStorage(
         File(p.join(storageDir.path, 'storage.json')),
       ),
       _settings = _MutableSettingsView(settings),
       _log = _DeveloperPluginLogger(pluginId) {
    // The credential store writes through the settings view, and that is the
    // whole reason it is built here rather than in the initialiser list above.
    // A `secret` setting is one value with two doors onto it — a plugin reads
    // it through `settings.value`, and the settings screen writes it through
    // `credentials.writeSecret` — and before this they were two unconnected
    // copies: the view was filled once at activation, so pasting a credential
    // did nothing at all until the app was restarted.
    _credentials = _SecretStoreCredentialStore(
      pluginId,
      onWrite: _settings.set,
    );
    // Built from the same `_credentials` instance above, never a second
    // store — a capture and a manually pasted secret must always land in the
    // same place. Real only on Android/iOS, matching
    // `supportedEmbedsHere`'s "only where there is a web view to render
    // into" rule; every other platform gets an honest refusal.
    _sessionCapture = Platform.isAndroid || Platform.isIOS
        ? SessionCaptureController(
            credentials: _credentials,
            manifest: sessionCaptureManifest,
          )
        : const _UnsupportedSessionCaptureController();
    // Android/iOS get the `webview_flutter`-backed implementation; Windows
    // gets the `flutter_inappwebview`-backed one — see
    // `plugin_webview_controller_desktop.dart`'s doc comment for why this is
    // a separate class rather than a shared one, and why macOS stays on the
    // unsupported stub (no `macos/` runner project in this repo yet). Linux
    // stays on the unsupported stub too, not because there's no web view to
    // render into, but because `flutter_inappwebview`'s Linux backend needs a
    // WPE WebKit toolchain no mainstream distro packages yet — see the
    // `flutter_inappwebview` dependency's doc comment in pubspec.yaml.
    if (Platform.isAndroid || Platform.isIOS) {
      _webView = const PluginWebViewController();
    } else if (Platform.isWindows) {
      _webView = const DesktopPluginWebViewController();
    } else {
      _webView = const UnsupportedPluginWebViewController();
    }
  }

  final Set<SwayvePermission> _grantedPermissions;

  final _PluginHttpClient _httpClient;
  final SwayvePluginStorage _storage;
  final SwayvePluginLogger _log;
  final _MutableSettingsView _settings;
  late final SwayveCredentialStore _credentials;
  late final SwayveWebViewController _webView;
  late final SwayveSessionCaptureController _sessionCapture;

  @override
  Set<SwayvePermission> get grantedPermissions => _grantedPermissions;

  @override
  SwayveHttpClient get http =>
      guard(SwayvePermission.network, () => _httpClient);

  @override
  SwayvePluginStorage get storage =>
      guard(SwayvePermission.localPluginStorage, () => _storage);

  @override
  SwayveCredentialStore get credentials =>
      guard(SwayvePermission.externalAuth, () => _credentials);

  @override
  SwayveWebViewController get webView =>
      guard(SwayvePermission.webview, () => _webView);

  @override
  SwayveSessionCaptureController get sessionCapture => guardAll(const {
    SwayvePermission.webview,
    SwayvePermission.externalAuth,
  }, () => _sessionCapture);

  @override
  SwayvePluginLogger get log => _log;

  @override
  SwayveSettingsView get settings => _settings;

  @override
  SwayveHostInfo get host => SwayveHostInfo(
    swayveVersion: Version.tryParse(kAppVersion) ?? const Version(0, 0, 0),
    swayvePluginApi: kSwayvePluginApiVersion,
    platform: _currentPlatform(),
    supportedEmbeds: supportedEmbedsHere(),
    locale: _bcp47Locale(Platform.localeName),
  );

  /// The embed kinds this build can actually put on screen.
  ///
  /// `webview_flutter` ships an implementation for Android and iOS and for
  /// nothing else, so those two are the honest answer and the desktops get an
  /// empty set. That distinction is not cosmetic: the SDK asks a plugin to
  /// check this *before* returning a `webEmbed`, and a host that over-claimed
  /// would turn a clear capability mismatch into a track that fails at
  /// playback time with nothing to explain it.
  ///
  /// [SwayveWebEmbedKind.iframe] is never offered. An iframe is the web
  /// build's answer and this app has no web build; claiming it would be a
  /// promise about a surface that does not exist here.
  ///
  /// A function rather than a constant because it is a fact about the platform
  /// this copy is running on, and a `const` set would have to be one answer
  /// for all of them.
  static Set<SwayveWebEmbedKind> supportedEmbedsHere() =>
      Platform.isAndroid || Platform.isIOS
      ? const {SwayveWebEmbedKind.inAppWebView}
      : const {};

  // ---------------------------------------------------------- registration
  //
  // Only valid during `initialize`, per the SDK contract; `PluginManager`
  // discards the context (and everything registered on it) the moment the
  // plugin is disabled or deleted.
  //
  // `PluginCatalog` is what reads these, reaching them through
  // `PluginManager.contextFor`. They are plain public lists rather than
  // getters returning copies because a plugin only ever writes them during
  // `initialize` — after that the context is handed nowhere a plugin can
  // reach it again, and defensive copying on every search would be work done
  // against a caller that does not exist.

  final List<SwayveSearchProvider> registeredSearchProviders = [];
  final List<SwayveCatalogProvider> registeredCatalogProviders = [];
  final List<SwayveStreamProvider> registeredStreamProviders = [];
  final List<SwayveMetadataProvider> registeredMetadataProviders = [];
  final List<SwayveMetadataSearchProvider> registeredMetadataSearchProviders =
      [];
  final List<SwayveLyricsProvider> registeredLyricsProviders = [];
  final List<SwayveScrobbleProvider> registeredScrobbleProviders = [];
  final List<SwayveArtworkProvider> registeredArtworkProviders = [];
  final List<SwayvePlaylistProvider> registeredPlaylistProviders = [];
  final List<SwayveRadioProvider> registeredRadioProviders = [];
  final List<SwayveVisualsProvider> registeredVisualsProviders = [];
  final List<SwayveArtistActivityProvider> registeredArtistActivityProviders =
      [];
  final List<SwayveAuthProvider> registeredAuthProviders = [];
  final List<SwayveLibraryProvider> registeredLibraryProviders = [];
  final List<SwayveLibraryPushProvider> registeredLibraryPushProviders = [];

  @override
  void registerSearchProvider(SwayveSearchProvider provider) =>
      registeredSearchProviders.add(provider);

  @override
  void registerCatalogProvider(SwayveCatalogProvider provider) =>
      registeredCatalogProviders.add(provider);

  @override
  void registerStreamProvider(SwayveStreamProvider provider) =>
      registeredStreamProviders.add(provider);

  @override
  void registerMetadataProvider(SwayveMetadataProvider provider) =>
      registeredMetadataProviders.add(provider);

  @override
  void registerMetadataSearchProvider(SwayveMetadataSearchProvider provider) =>
      registeredMetadataSearchProviders.add(provider);

  @override
  void registerLyricsProvider(SwayveLyricsProvider provider) =>
      registeredLyricsProviders.add(provider);

  @override
  void registerScrobbleProvider(SwayveScrobbleProvider provider) =>
      registeredScrobbleProviders.add(provider);

  @override
  void registerArtworkProvider(SwayveArtworkProvider provider) =>
      registeredArtworkProviders.add(provider);

  @override
  void registerPlaylistProvider(SwayvePlaylistProvider provider) =>
      registeredPlaylistProviders.add(provider);

  @override
  void registerRadioProvider(SwayveRadioProvider provider) =>
      registeredRadioProviders.add(provider);

  @override
  void registerVisualsProvider(SwayveVisualsProvider provider) =>
      registeredVisualsProviders.add(provider);

  @override
  void registerArtistActivityProvider(SwayveArtistActivityProvider provider) =>
      registeredArtistActivityProviders.add(provider);

  @override
  void registerAuthProvider(SwayveAuthProvider provider) =>
      registeredAuthProviders.add(provider);

  @override
  void registerLibraryProvider(SwayveLibraryProvider provider) =>
      registeredLibraryProviders.add(provider);

  @override
  void registerLibraryPushProvider(SwayveLibraryPushProvider provider) =>
      registeredLibraryPushProviders.add(provider);

  /// Releases what this context itself owns — the HTTP client's underlying
  /// connections. Not part of `SwayvePluginContext`; `PluginManager` calls
  /// this after `plugin.dispose()` returns.
  void dispose() {
    _httpClient.close();
    _settings.dispose();
  }

  SwayvePlatform _currentPlatform() {
    if (Platform.isAndroid) return SwayvePlatform.android;
    if (Platform.isIOS) return SwayvePlatform.ios;
    if (Platform.isMacOS) return SwayvePlatform.macos;
    if (Platform.isLinux) return SwayvePlatform.linux;
    return SwayvePlatform.windows;
  }
}

/// Turns `Platform.localeName` into the BCP-47 tag [SwayveHostInfo.locale]
/// promises a plugin.
///
/// ## Why this exists
///
/// `Platform.localeName` is not one format — it is whatever the platform's
/// own locale API hands back. Windows and macOS already answer with
/// something BCP-47-shaped (`en-US`), so this is a no-op there. Linux
/// answers with the POSIX form (`en_US.UTF-8`, sometimes with a `@modifier`
/// on top) — underscored, and carrying a codeset the web has no field for.
/// A plugin that trusts the SDK's own contract and sends that string
/// straight out as an `Accept-Language` header, as YouTube Music's InnerTube
/// client does, gets `en_US.UTF-8` refused with a 400 — not because the
/// plugin did anything wrong, but because this host handed it a value the
/// contract says can't occur.
///
/// Strips the codeset and any `@modifier` first — both are POSIX-only and
/// have no BCP-47 equivalent to keep — then swaps the remaining `_` for `-`.
///
/// POSIX also has a locale that isn't a language at all: `C` (aliased as
/// `POSIX`), the "no locale configured" sentinel a Linux process gets when
/// nothing set `LANG`/`LC_ALL` — WSL's default. Passed through unchanged it
/// becomes the one-letter tag `c`, which is not a real language subtag; a
/// plugin that forwards it as-is, as YouTube Music's InnerTube client does
/// for `hl`, gets every request refused with a 400 that has nothing to do
/// with the plugin. `en-US` is the same fallback used everywhere else in this
/// codebase when no locale is known.
String _bcp47Locale(String raw) {
  final stripped = raw.split('.').first.split('@').first;
  if (stripped == 'C' || stripped == 'POSIX') return 'en-US';
  return stripped.replaceAll('_', '-');
}

// ---------------------------------------------------------------------- http

/// Wraps `package:http` into the SDK's `SwayveHttpClient` contract: a
/// non-2xx status comes back as a response, transport failures become
/// `SwayvePluginUnavailableException`, and a blown deadline becomes
/// `SwayvePluginTimeoutException`.
///
/// Host-side allow-listing of the manifest's declared hosts is not enforced
/// here — the SDK's isolation model puts that on the plugin's own review
/// (principle 4), and nothing this pass wires up yet reads a manifest's
/// `network.hosts` back at request time.
class _PluginHttpClient implements SwayveHttpClient {
  final http.Client _client = http.Client();

  @override
  Future<SwayveHttpResponse> get(
    Uri url, {
    Map<String, String>? headers,
    Duration? timeout,
    SwayveCancellationToken? cancel,
  }) => _send(() => _client.get(url, headers: headers), url, timeout, cancel);

  @override
  Future<SwayveHttpResponse> post(
    Uri url, {
    Map<String, String>? headers,
    Object? body,
    Duration? timeout,
    SwayveCancellationToken? cancel,
  }) {
    Object? sendBody = body;
    final sendHeaders = {...?headers};
    if (body != null && body is! String && body is! List<int>) {
      sendBody = jsonEncode(body);
      sendHeaders.putIfAbsent('content-type', () => 'application/json');
    }
    return _send(
      () => _client.post(url, headers: sendHeaders, body: sendBody),
      url,
      timeout,
      cancel,
    );
  }

  @override
  Future<SwayveHttpResponse> postMultipart(
    Uri url, {
    Map<String, String>? headers,
    required Map<String, String> fields,
    required SwayveMultipartFile file,
    Duration? timeout,
    SwayveCancellationToken? cancel,
  }) {
    Future<http.Response> send() async {
      final request = http.MultipartRequest('POST', url)
        ..fields.addAll(fields)
        ..files.add(
          http.MultipartFile.fromBytes(
            file.fieldName,
            file.bytes,
            filename: file.filename,
            contentType: file.contentType == null
                ? null
                : MediaType.parse(file.contentType!),
          ),
        );
      if (headers != null) request.headers.addAll(headers);
      final streamed = await _client.send(request);
      return http.Response.fromStream(streamed);
    }

    return _send(send, url, timeout, cancel);
  }

  Future<SwayveHttpResponse> _send(
    Future<http.Response> Function() send,
    Uri url,
    Duration? timeout,
    SwayveCancellationToken? cancel,
  ) async {
    cancel?.throwIfCancelled();
    final budget = timeout ?? SwayveTimeouts.request;
    try {
      final response = cancel == null
          ? await send().timeout(budget)
          : await Future.any<http.Response>([
              send().timeout(budget),
              cancel.whenCancelled.then(
                (_) => throw const SwayvePluginCancelledException(),
              ),
            ]);
      return SwayveHttpResponse(
        statusCode: response.statusCode,
        headers: response.headers,
        bodyBytes: response.bodyBytes,
      );
    } on SwayvePluginCancelledException {
      rethrow;
    } on TimeoutException {
      throw SwayvePluginTimeoutException(
        'The request to $url timed out.',
        limit: budget,
      );
    } catch (error) {
      throw SwayvePluginUnavailableException(
        'The request to $url failed.',
        cause: error,
      );
    }
  }

  void close() => _client.close();
}

// ------------------------------------------------------------------ storage

/// A plugin's isolated key-value store, backed by one JSON file inside its
/// own directory under `AppPaths.pluginDir`.
///
/// Read-modify-write, with no in-memory cache: storage calls are rare enough
/// (preferences, cursors) that re-reading the file every time is simpler than
/// keeping a cache coherent, and it means two `PluginHostContext`s for the
/// same plugin — which should never happen, but never is a promise worth
/// keeping cheaply — can't silently diverge.
class _JsonFileStorage implements SwayvePluginStorage {
  _JsonFileStorage(this._file);

  final File _file;

  @override
  Future<String?> read(String key) {
    _checkKey(key);
    return _readAll().then((data) {
      final value = data[key];
      return value is String ? value : null;
    });
  }

  @override
  Future<void> write(String key, String value) {
    _checkKey(key);
    return _mutate((data) => data[key] = value);
  }

  @override
  Future<void> delete(String key) {
    _checkKey(key);
    return _mutate((data) => data.remove(key));
  }

  @override
  Future<void> clear() => _writeAll(const {});

  /// Throws synchronously — before any I/O starts — so a malformed key never
  /// reads as "the value doesn't exist yet".
  void _checkKey(String key) {
    if (!SwayvePluginStorage.keyPattern.hasMatch(key)) {
      throw ArgumentError.value(
        key,
        'key',
        'must match ${SwayvePluginStorage.keyPattern.pattern}',
      );
    }
  }

  Future<void> _mutate(void Function(Map<String, Object?> data) apply) async {
    final data = await _readAll();
    apply(data);
    await _writeAll(data);
  }

  Future<Map<String, Object?>> _readAll() async {
    if (!_file.existsSync()) return {};
    try {
      final raw = await _file.readAsString();
      if (raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      return decoded is Map<String, Object?> ? decoded : {};
    } catch (_) {
      // A file this plugin cannot make sense of reads as empty rather than
      // throwing — the same "possibly null" contract every read already
      // carries.
      return {};
    }
  }

  Future<void> _writeAll(Map<String, Object?> data) async {
    await _file.parent.create(recursive: true);
    await _file.writeAsString(jsonEncode(data));
  }
}

/// Secret storage for a plugin's own credentials.
///
/// A thin adapter onto [PluginSecretStore] — this class supplies the
/// `pluginId` half of the key once, at construction, so the rest of the host
/// (and every plugin calling through `SwayveCredentialStore`) never has to
/// think about namespacing again. The real work — trying the native keychain
/// first, falling back to a plaintext file only when that fails, and never
/// hard-failing a sign-in over an unavailable key store — lives in
/// [PluginSecretStore]'s own doc comment; this class exists only to satisfy
/// the SDK's narrower three-method contract on top of it.
///
/// This used to be `_JsonFileCredentialStore`, writing its own plaintext JSON
/// straight to disk with no pretence of protecting it. That file is gone —
/// [PluginSecretStore] fell back to the same shape of file when it has to,
/// but tries the OS keychain first, which this class never did.
class _SecretStoreCredentialStore implements SwayveCredentialStore {
  _SecretStoreCredentialStore(this._pluginId, {required this.onWrite});

  final String _pluginId;

  /// Told about every write and every deletion, with the value the store now
  /// holds — see [_MutableSettingsView] for why the two have to stay in step.
  final void Function(String key, String? value) onWrite;

  static const _store = PluginSecretStore();

  @override
  Future<String?> readSecret(String key) => _store.read(_pluginId, key);

  @override
  Future<void> writeSecret(String key, String value) async {
    await _store.write(_pluginId, key, value);
    onWrite(key, value);
  }

  @override
  Future<void> deleteSecret(String key) async {
    await _store.delete(_pluginId, key);
    onWrite(key, null);
  }
}

// ------------------------------------------------------------------ settings

/// What the plugin's settings are worth right now.
///
/// Seeded at activation by `PluginManager`, which reads every `secret`
/// setting the manifest declares out of the key store before the plugin is
/// handed this — `secret` is the only settings kind the host renders a field
/// for today, so it is the only kind there is anything to seed.
///
/// Kept up to date afterwards by the credential store this context also owns,
/// because the alternative is a snapshot that silently goes stale. The SDK is
/// explicit that it must not: "the user can change them while the plugin is
/// running", and the plugins that read a credential do it through a closure
/// they call on every request, precisely so a value pasted mid-session takes
/// effect without a restart. A settings view filled once at activation turns
/// that design into "restart the app after signing in".
class _MutableSettingsView implements SwayveSettingsView {
  _MutableSettingsView(Map<String, Object?>? initial)
    : _values = {...?initial};

  final Map<String, Object?> _values;
  final StreamController<void> _changes = StreamController<void>.broadcast();

  /// Records [value] for [settingId] — null meaning the setting is now unset
  /// — and tells anybody listening that something moved.
  void set(String settingId, Object? value) {
    if (_values[settingId] == value) return;
    if (value == null) {
      _values.remove(settingId);
    } else {
      _values[settingId] = value;
    }
    if (!_changes.isClosed) _changes.add(null);
  }

  void dispose() => unawaited(_changes.close());

  /// Tested rather than cast, which the SDK requires in as many words:
  /// "asking for the wrong type returns `null` rather than throwing, so that
  /// a manifest change cannot crash a running plugin".
  @override
  T? value<T>(String settingId) {
    final value = _values[settingId];
    return value is T ? value : null;
  }

  @override
  Stream<void> get changes => _changes.stream;
}

// ------------------------------------------------------------------- webview
//
// The real, interactive `presentForResult` implementation is
// `PluginWebViewController` (`plugin_webview_controller.dart`), used on
// Android/iOS; `UnsupportedPluginWebViewController` (same file) covers every
// other platform, alongside `_UnsupportedSessionCaptureController` below for
// the same reason — no web view here to show one in. Two different surfaces
// wear the word "webview" in the SDK: `supportedEmbeds` below is about
// rendering a page the host controls to play something it cannot decode
// (`video_view.dart`); `presentForResult` is handing the user a sign-in page
// belonging to somebody else's service and watching for the redirect. Kept
// as genuinely separate classes for the same reason `_sessionCapture` and
// `_webView` are two fields rather than one: a sign-in flow needs a chrome,
// a cancel, a way to read the address it is really talking to, and a
// redirect matcher; the playback surface needs none of those and must never
// grow them by accident.

/// No `session_capture` surface on a platform `webview_flutter` has no
/// backend for — see [PluginHostContext.supportedEmbedsHere] and
/// `UnsupportedPluginWebViewController`, the same refusal for the same
/// reason. Windows, macOS and Linux get this unconditionally, regardless of
/// what a plugin's manifest declared, because there is no web view here to
/// show one in.
class _UnsupportedSessionCaptureController
    implements SwayveSessionCaptureController {
  const _UnsupportedSessionCaptureController();

  @override
  Future<SwayveSessionCaptureResult> presentForSessionCapture(
    Uri start, {
    required bool Function(Uri url) isComplete,
    Duration? timeout,
  }) {
    throw const SwayvePluginUnsupportedException(
      'Session capture is not implemented on this platform.',
    );
  }
}

// --------------------------------------------------------------------- logger

/// Routes every line into the app's own log *and* `dart:developer`'s `log()`,
/// tagged with the plugin's id so a report carries evidence of which plugin
/// said what.
///
/// ## Why both, and why the app log is the important half
///
/// This used to write to `dart:developer` alone. That is the debugger
/// console: useful while attached to a running debug build, and completely
/// invisible everywhere else. In a release build on somebody's phone —
/// which is the only place most of these lines will ever be written —
/// a plugin's own logging went nowhere at all.
///
/// The cost of that is not academic. `visuals` announces which of its
/// sources are configured the moment it starts, exactly so that "the
/// background isn't moving" can be answered by reading one line. That line
/// was being written to a console nobody was watching, so a diagnostic
/// report — the thing a person actually sends when something is wrong —
/// showed a plugin that had apparently said nothing at all, and there was no
/// way to tell an unconfigured plugin from a broken one from a silent one.
///
/// So every line now also goes to [AppLog] under [LogSubsystem.plugin],
/// carrying the plugin id as data. `dart:developer` is kept because it is
/// still the nicer surface when a debugger *is* attached, and because
/// dropping it would make debug builds worse to fix a release problem.
///
/// Errors and stack traces travel with the line rather than being flattened
/// into the message, so a report keeps the same detail a console would.
class _DeveloperPluginLogger implements SwayvePluginLogger {
  const _DeveloperPluginLogger(this._pluginId);

  final String _pluginId;

  @override
  void debug(String message, {Object? error, StackTrace? stackTrace}) {
    Log.debug(LogSubsystem.plugin, message, data: _data);
    _developer(message, level: 500, error: error, stackTrace: stackTrace);
  }

  @override
  void info(String message) {
    Log.info(LogSubsystem.plugin, message, data: _data);
    _developer(message, level: 800);
  }

  @override
  void warn(String message, {Object? error, StackTrace? stackTrace}) {
    Log.warn(LogSubsystem.plugin, message, data: _data, error: error);
    _developer(message, level: 900, error: error, stackTrace: stackTrace);
  }

  @override
  void error(String message, {Object? error, StackTrace? stackTrace}) {
    Log.error(
      LogSubsystem.plugin,
      message,
      data: _data,
      error: error,
      stack: stackTrace,
    );
    _developer(message, level: 1000, error: error, stackTrace: stackTrace);
  }

  /// The one field every line carries: which plugin is talking.
  Map<String, Object?> get _data => <String, Object?>{'plugin': _pluginId};

  void _developer(
    String message, {
    required int level,
    Object? error,
    StackTrace? stackTrace,
  }) => developer.log(
    message,
    name: _pluginId,
    level: level,
    error: error,
    stackTrace: stackTrace,
  );
}
