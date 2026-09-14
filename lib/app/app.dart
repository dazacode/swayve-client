import 'dart:async';
import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart'
    show SwayvePlayableKind, SwayvePluginException;

import '../core/audio/level_envelope.dart';
import '../core/app_info.dart';
import '../core/database/app_database.dart';
import '../core/localization/romanization_service.dart';
import '../core/localization/translation_service.dart';
import '../core/lyrics/lyrics_service.dart';
import '../core/native/chrome_bridge.dart';
import '../core/native/mac_window_chrome.dart';
import '../core/plugins/plugin_catalog.dart';
import '../core/plugins/plugin_manager.dart';
import '../core/search/plugin_catalog_gateway.dart';
import '../core/search/search_coordinator.dart';
import '../core/services/accent_controller.dart';
import '../core/services/app_paths.dart';
import '../core/services/app_role.dart';
import '../core/services/launch_update_notice.dart';
import '../core/services/library_store.dart';
import '../core/services/player_controller.dart';
import '../core/services/reduce_motion.dart';
import '../core/services/sound_controller.dart';
import '../core/services/theme_controller.dart';
import '../core/services/updates/update_service.dart';
import '../core/services/window_frame.dart';
import '../core/wordmarks/artist_wordmarks.dart';
import '../core/diagnostics/log.dart';
import '../core/diagnostics/log_event.dart';
import '../core/widgets/adaptive.dart';
import '../core/widgets/common.dart';
import '../design/design.dart';
import '../desktop/desktop_controller.dart';
import '../desktop/metadata/artist_service.dart';
import '../desktop/metadata/metadata_service.dart';
import '../features/import/import_music_screen.dart';
import '../features/onboarding/intro_flow.dart';
import '../features/pairing/pair_and_sync.dart';
import '../features/settings/plugins_settings_screen.dart' show addPlugin;
import '../features/settings/title_display_controller.dart';
import '../features/settings/update_sheet.dart';
import '../features/setup/setup_screen.dart' show openSetup;
import '../main.dart' show applySystemBarsForGround;
import '../mobile/mobile_controller.dart';
import 'router.dart';
import 'shell/chrome_policy.dart';
import 'shell/desktop_shell.dart';
import 'shell/mac_menu_bar.dart';
import 'shell/mobile_shell.dart';
import 'splash.dart';
import 'theme/fluent.dart';
import 'theme/platform.dart';

/// Root widget. Wires the object graph and picks the shell for this device.
class SwayveApp extends StatelessWidget {
  const SwayveApp({
    required this.role,
    required this.database,
    required this.library,
    required this.player,
    required this.sound,
    required this.accent,
    required this.theme,
    required this.plugins,
    required this.catalog,
    this.desktop,
    this.mobile,
    this.metadata,
    super.key,
  });

  final AppRole role;
  final AppDatabase database;
  final LibraryStore library;
  final PlayerController player;
  final SoundController sound;

  /// Which colour the interface is wearing, and where it came from.
  final AccentController accent;

  /// Which ground it is standing on — light, dark, or whatever the system says.
  final ThemeController theme;

  /// The installed plugins and their lifecycle.
  final PluginManager plugins;

  /// What those plugins know, as libraries this app can list and play from.
  final PluginCatalog catalog;

  final DesktopController? desktop;
  final MobileController? mobile;

  /// Desktop only: corrections to the library's metadata.
  final MetadataService? metadata;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<AppRole>.value(value: role),
        Provider<AppDatabase>.value(value: database),
        ChangeNotifierProvider<LibraryStore>.value(value: library),
        ChangeNotifierProvider<PlayerController>.value(value: player),
        ChangeNotifierProvider<SoundController>.value(value: sound),
        // Built lazily rather than handed in from `main()`: unlike `sound`,
        // this needs no platform channel touched before the first frame, and
        // it stays inert — no native metering, no ticking — until a
        // visualiser widget actually calls `activate()`.
        ChangeNotifierProvider<LevelEnvelope>(
          create: (_) => LevelEnvelope(sound: sound),
        ),
        ChangeNotifierProvider<AccentController>.value(value: accent),
        ChangeNotifierProvider<ThemeController>.value(value: theme),
        if (desktop != null)
          ChangeNotifierProvider<DesktopController>.value(value: desktop!),
        if (mobile != null)
          ChangeNotifierProvider<MobileController>.value(value: mobile!),
        if (metadata != null)
          ChangeNotifierProvider<MetadataService>.value(value: metadata!),
        // Built here rather than handed in like the others, because nothing
        // outside the artist screens ever needs to reach it and startup has no
        // use for it — there is no server to bring up and no folder to watch,
        // only a table that is read when somebody opens an artist.
        if (role.isDesktop)
          ChangeNotifierProvider<ArtistProfileService>(
            create: (_) => ArtistProfileService(
              database: database,
              library: library,
              paths: AppPaths.instance,
            ),
          ),
        // Plugin management is available on both shells — unlike the artist
        // service above, nothing about importing or running a plugin is
        // desktop-only.
        //
        // Built in `main()` rather than here, unlike everything else that used
        // to be created at this line. `MobileController` takes the catalogue
        // as a constructor argument — a plugin is one of the libraries it
        // composes — and a provider created inside the tree comes into
        // existence after that controller does.
        ChangeNotifierProvider<PluginManager>.value(value: plugins),
        ChangeNotifierProvider<PluginCatalog>.value(value: catalog),
        // The three below are built here rather than in `main()`, and that is
        // the difference between them and everything above this line. The
        // objects handed in as arguments all have to exist before the first
        // frame — the accent would flash, the theme would flash, and
        // `MobileController` takes the catalogue as a constructor argument, so
        // none of them can be born inside the tree. None of these three is in
        // that position. Nothing about them is read before a screen asks, so
        // they follow `ArtistProfileService`'s pattern instead: `create:`
        // rather than `.value`, which also hands the provider responsibility
        // for disposing them. That matters most for the search coordinator,
        // which holds an in-flight generation and a set of futures it has to
        // stop caring about; `.value` would have left all three alive for the
        // life of the process with nobody owning their teardown.
        //
        // Order is significant here in a way it is not further up. Provider
        // resolves a `create:` closure against the providers *above* it, so
        // anything that grows a dependency on the translation service has to
        // sit below it; the reverse would resolve to a `ProviderNotFoundError`
        // at the first search rather than at compile time. They are therefore
        // declared cheapest-and-most-depended-upon first.

        // The update path, from "is there a newer one" through to installing
        // it. Above the shells rather than inside About, because a download
        // has to survive the screen that started it being closed — see
        // [UpdateService] for the rest of that argument. Inert until something
        // asks it a question: constructing it touches no network and no disk.
        ChangeNotifierProvider<UpdateService>(create: (_) => UpdateService()),
        // The title preference. Read by every list, grid and now-playing view
        // that prints a name, which is why it is this high in the tree rather
        // than scoped to the screens that set it.
        ChangeNotifierProvider<TitleDisplayController>(
          create: (_) => TitleDisplayController(database: database),
        ),
        // Whether names may be sent away to be translated. Off until somebody
        // asks, so on the overwhelming majority of launches this object exists
        // and never touches the network at all.
        ChangeNotifierProvider<TranslationService>(
          create: (_) => TranslationService(database: database),
        ),
        // Lyric pronunciation is host-side and has no plugin-specific
        // knowledge. It owns only an in-memory on-demand cache, so disposing
        // it is enough to release its state when the app provider tree closes.
        Provider<RomanizationService>(create: (_) => RomanizationService()),
        // Lyrics, LRCLIB and Genius alike. A plain class rather than a
        // `ChangeNotifier` — nothing about a lookup is state this app needs to
        // watch, only something Now Playing calls into — and cross-platform
        // like the two above it, unlike [ArtistProfileService]: a lyrics view
        // has to work wherever a song is playing, mobile included.
        Provider<LyricsService>(
          create: (context) => LyricsService(
            database,
            pluginCatalog: context.read<PluginCatalog>(),
          ),
        ),
        // Artist wordmarks — an artist's name in their own lettering, on
        // their own page. A plain class for the same reason the lyrics
        // service above is one, cross-platform for the same reason too: the
        // artist page is the same page on both shells, and there is nothing
        // about resolving a picture that only a computer can do.
        //
        // `create:` rather than `.value` so the provider owns the teardown —
        // this holds three HTTP clients, and none of them should outlive the
        // app the way a `.value` provider's object would.
        Provider<ArtistWordmarks>(
          create: (_) =>
              ArtistWordmarks(database: database, paths: AppPaths.instance),
          dispose: (_, wordmarks) => wordmarks.close(),
        ),
        // The federated search, composed from the things that can answer a
        // query: this device's own library, every plugin that declares it can
        // search, and — only to name the computer an unstamped row came from —
        // the mobile controller.
        //
        // The controller is handed over as a *function* rather than as itself,
        // and that is the coordinator's own boundary rather than a style
        // choice: attribution needs one answer from it, and taking the whole
        // controller would put the sync engine and the plugin host behind
        // every ranking test. `attributeUnstamped` is null on the desktop,
        // where the question cannot arise — there is one library on a computer
        // and everything in it came from that machine.
        //
        // The catalogue is handed over through [PluginCatalogGateway] rather
        // than directly, which is the seam that file exists for: the
        // coordinator wants three methods, not the whole of [PluginCatalog],
        // and wrapping here is what lets a test drive it without a database, a
        // temporary directory and a running plugin host. The wrapper is
        // stateless and holds nothing but the reference, so building one at
        // this line costs nothing and there is nothing of it to dispose — what
        // the provider disposes is the coordinator, and the catalogue it wraps
        // outlives both.
        ChangeNotifierProvider<SearchCoordinator>(
          create: (_) {
            // Copied into a local before the closure below captures it.
            // [mobile] is a field, and a field cannot be promoted to
            // non-nullable inside a callback that outlives the check — the
            // callback runs whenever a query needs attributing, and nothing
            // can prove the field still holds what it held here. The same
            // local is taken further down this file for the same reason.
            final controller = mobile;
            return SearchCoordinator(
              library: library,
              plugins: PluginCatalogGateway(catalog),
              attributeUnstamped: controller == null
                  ? null
                  : (track) => controller.deviceForTrack(track)?.id,
            );
          },
        ),
      ],
      // Two values can change the theme, and this selects exactly those two.
      // Watching either controller wholesale would rebuild `MaterialApp` on
      // every notification, and `MaterialApp` sits above every navigator in the
      // product.
      //
      // The pair is carried as a record rather than as two nested selectors.
      // Records have structural equality, so `Selector2` compares them the same
      // way it compared the single `Color?` before — the guard stays exactly as
      // tight, and a notification that changed neither still rebuilds nothing.
      // Nesting a second `Selector` inside the first would have worked too, and
      // would have put a second element between `MultiProvider` and the app for
      // no benefit.
      child: Selector2<AccentController, ThemeController, (Color?, ThemeMode)>(
        selector: (_, accent, theme) => (accent.seed, theme.mode),
        builder: (context, state, _) => _app(state.$1, state.$2),
      ),
    );
  }

  /// The application, wearing one accent on whichever ground is in force.
  ///
  /// `MaterialApp` cross-fades a theme change over its own animation duration,
  /// and [MusicTheme.lerp] carries every slot across with it — so changing
  /// record travels from one colour to the next rather than cutting, and so
  /// does changing ground.
  ///
  /// Both themes are built on every rebuild rather than only the one in force,
  /// which is the point: `themeMode: ThemeMode.system` means the *platform*
  /// decides which is used, and it can change that decision at sunset without
  /// telling this widget anything. Handing `MaterialApp` only one theme and
  /// picking it here would mean the app failed to follow the system exactly
  /// when following the system is the whole setting.
  ///
  /// The seed is normalised twice, once per ground, and that is not redundant.
  /// A record's colour that is legible on near-black is frequently invisible on
  /// white — a yellow sleeve is the obvious case — so the same seed genuinely
  /// has to produce two different accents. See [AccentPalette.from].
  Widget _app(Color? seed, ThemeMode mode) {
    return MaterialApp(
      title: 'Swayve',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(
        accent: AccentPalette.fromTint(seed, ground: GroundPalette.light),
      ),
      darkTheme: AppTheme.dark(
        accent: AccentPalette.fromTint(seed, ground: GroundPalette.dark),
      ),
      themeMode: mode,
      // Rubber-band overscroll and Apple's drag behaviour on iOS, Material's
      // clamp-and-glow elsewhere. Applied at the root so every list in the
      // app agrees without each one remembering to ask.
      scrollBehavior: const AppScrollBehavior(),
      // Tells iOS 26's native tab bar what Flutter is presenting, for every
      // route that goes to the *root* navigator — Now Playing, pairing, and
      // every dialog, prompt and action sheet in the app. The four per-tab
      // navigators install the same observer themselves; see
      // `MobileShell.build` and `app/shell/chrome_policy.dart`. Inert
      // everywhere the chrome channel isn't registered, which is every
      // platform but iOS 26.
      navigatorObservers: [rootChromeObserver],
      // WinUI's controls need their own translations — the navigation view's
      // tooltips, the dialogs' default labels. MaterialApp keeps its own
      // delegates alongside this one.
      localizationsDelegates: const [fluent.FluentLocalizations.delegate],
      builder: (context, child) {
        // iOS Dynamic Type can more than double text size. Honouring it
        // fully would break rows and bars that have to stay a fixed height
        // to hold artwork; ignoring it would be worse. Clamping to 1.3
        // keeps larger-text settings working while the chrome still fits.
        final scaler = MediaQuery.textScalerOf(
          context,
        ).clamp(minScaleFactor: 1, maxScaleFactor: 1.3);
        final content = child ?? const SizedBox.shrink();

        return WindowFrame(
          // Windows only, and here rather than higher up for the same reason
          // the Fluent theme is here: this closure is below `MaterialApp`, so
          // the ground it reads is the one that was actually chosen rather
          // than the setting that asked for it.
          //
          // `disableAnimations` is OR'd with `ReduceMotionSignal` rather than
          // replaced by it: Android's own platform flag already carries the
          // truth and has no reason to be second-guessed, and OR is what
          // still reduces motion correctly on the one platform whose flag is
          // wrong (see that class's own doc for why iOS needs the help at
          // all). Listened to here, once, rather than by each animated
          // widget individually — the same reasoning `AppMotion.of` already
          // applies to the ambient flag, just fed a corrected input.
          child: ValueListenableBuilder<bool>(
            valueListenable: ReduceMotionSignal.instance,
            builder: (context, reduceMotionOverride, _) => ValueListenableBuilder<double>(
              // What iOS 26's native tab bar and mini player are covering,
              // as native measures it. Applied here, into the one
              // `MediaQuery` the whole app already inherits, because that is
              // where every existing consumer is already looking:
              // `listBottomPadding` reads `MediaQuery.paddingOf`, every
              // `SafeArea(bottom: true)` reads the same, and `Scaffold`'s
              // `extendBody` republishes it to a body. Nothing downstream
              // had to learn a new idiom.
              //
              // `max` rather than assignment, and that is what makes one
              // expression correct on four platforms. On iOS 26 the native
              // number is the larger and wins. Everywhere else nothing sends
              // one, it stays 0, and the platform's own inset — plus, on
              // Android, the Dart tab bar's height that `Scaffold` publishes
              // — is untouched. A stale or zero report can therefore only
              // ever fall back to the truth, never under-pad a list.
              valueListenable: ChromeBridge.chromeInset,
              builder: (context, chromeInset, _) => ValueListenableBuilder<double>(
                // The same idea at the opposite edge, on the one platform
                // where the app is drawing underneath its own window chrome.
                // The Mac window uses `fullSizeContentView`, so Flutter owns
                // the strip the titlebar occupies and every full-window
                // screen would otherwise put its top-left content beneath the
                // traffic lights. Published here, into the same `MediaQuery`,
                // so that every `SafeArea(top: true)` already in the app
                // clears it without being changed — `setup_screen.dart` and
                // `intro_flow.dart` are the two that needed it and neither
                // knows this value exists.
                //
                // `max` for `chromeInset`'s reason, and it earns it here too:
                // the number is zero in full screen, where macOS hides the
                // titlebar, so the padding follows the window between its two
                // states rather than reserving a dead band across the top of
                // a full-screen window.
                //
                // The desktop shell is the one screen that turns this inset
                // off — see its own `SafeArea` — and clears the buttons
                // horizontally instead, because a Mac's toolbar belongs *in*
                // the titlebar row rather than below it. That is the whole
                // reason this is a `MediaQuery` inset and not a `Padding`
                // around the app: one screen wants to sit in the strip, and
                // every other one wants to sit under it.
                valueListenable: MacWindowChrome.titlebarInset,
                builder: (context, titlebarInset, _) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    textScaler: scaler,
                    disableAnimations:
                        MediaQuery.of(context).disableAnimations ||
                        reduceMotionOverride,
                    padding: MediaQuery.of(context).padding.copyWith(
                      top: math.max(
                        MediaQuery.of(context).padding.top,
                        titlebarInset,
                      ),
                      bottom: math.max(
                        MediaQuery.of(context).padding.bottom,
                        chromeInset,
                      ),
                    ),
                  ),
                  child: ReinforcedGround(
                    seed: seed,
                    child: Builder(
                      builder: (context) {
                        // Read below the reinforced theme, so everything from here
                        // down agrees about which ground it is standing on.
                        final theme = Theme.of(context);
                        final ground = GroundPalette.of(
                          theme.brightness,
                          highContrast: MediaQuery.highContrastOf(context),
                        );

                        // The status and navigation bars are drawn by the
                        // operating system, over a canvas this app paints, so
                        // they are the one part of the interface that cannot
                        // read the theme for itself — it has to be told. Here
                        // rather than anywhere higher for the same reason the
                        // Fluent theme is here: this is the first point that
                        // knows the ground actually in force, after `themeMode`
                        // has resolved against the platform and after
                        // `ReinforcedGround` has had its say about high
                        // contrast. Told from any higher up, the answer is the
                        // setting rather than the result, and `ThemeMode.system`
                        // on a light phone paints white icons onto a white page.
                        //
                        // Safe to call from `build`: `setSystemUIOverlayStyle`
                        // compares against the style already in force and only
                        // sends a platform message when it differs, so the
                        // repeated calls a rebuild produces cost nothing.
                        applySystemBarsForGround(ground.brightness);

                        // Same reasoning as above, for the same reason:
                        // `ChromeBridge.setKeyboardVisible` only sends a platform
                        // message when the value actually changes, so calling it
                        // on every rebuild costs nothing. This is the one place
                        // that already reads `MediaQuery` for the whole app, so
                        // it is where keyboard visibility is observed centrally
                        // rather than by each screen that opens one.
                        ChromeBridge.setKeyboardVisible(
                          MediaQuery.viewInsetsOf(context).bottom > 0,
                        );

                        Widget below = content;

                        // Windows draws with WinUI's controls, which need their
                        // theme above them. It sits inside MaterialApp rather
                        // than replacing it: the screens either half of the app
                        // shares are built on Material, and a FluentApp would
                        // leave them without the ancestor they require.
                        //
                        // Both halves are read out of the Material theme rather
                        // than out of this widget's arguments, and that is what
                        // keeps them honest under `ThemeMode.system`: this
                        // closure runs below `MaterialApp`, so `Theme.of` has
                        // already resolved which of the two themes the platform
                        // actually chose. Passing `mode` down and branching on
                        // it here would leave WinUI dark on a light machine
                        // every time the setting said "system".
                        if (AppPlatform.isFluent) {
                          below = fluent.FluentTheme(
                            data: buildFluentTheme(
                              accent: theme.colorScheme.primary,
                              ground: ground,
                            ),
                            child: below,
                          );
                        }

                        // Everything below this line may contain widgets that
                        // still import `package:flutter/material.dart`, and as
                        // of Flutter 3.47 that is a different library from the
                        // one this app is built against.
                        //
                        // Five dependencies are in that position — fluent_ui,
                        // qr_flutter, mobile_scanner, webview_flutter and
                        // flutter_staggered_grid_view — and none of them can see
                        // the `ThemeData` or the localizations `MaterialApp` is
                        // now publishing, because those are `material_ui`
                        // types. The bridge maps them across. It is deprecated
                        // on arrival and is meant to be: it comes out the day
                        // the last of those five ships a migrated version.
                        // ignore: deprecated_member_use
                        return MaterialUiCompatibilityBridge(child: below);
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
      // The Mac's menu bar, and it belongs *here* rather than inside the shell
      // it describes. `MacMenuBar` has the long version of why; the short one
      // is that the platform menu is a singleton for the whole process and
      // `PlatformMenuBar` asserts on a second owner, so it has to be mounted
      // once, above everything that can be torn down and rebuilt. `SplashGate`
      // is exactly such a thing — it drops its `Stack` when the launch
      // animation finishes, which re-inflates the shell underneath it — and
      // `home` is the highest point in this tree that is still below the
      // providers the menu needs to read.
      //
      // A no-op everywhere but a Mac in the desktop role, so nothing about the
      // phone, Windows or Linux changes shape by its being here.
      home: MacMenuBar(
        child: _Bootstrap(
          role: role,
          onReady: _connectPlayerToNetwork,
          child: role.isDesktop ? const DesktopShell() : const MobileShell(),
        ),
      ),
    );
  }

  /// Lets the player fall back to streaming for songs that aren't stored on
  /// this device. Local files always win.
  ///
  /// Two kinds of elsewhere, and the branch between them lives here because
  /// this is the one place that already knows about both. A computer's music
  /// is resolved against the song's *own* computer rather than whichever one
  /// the Sync screen happens to be pointed at — a phone paired with a laptop
  /// and a desktop can be near either of them, and asking the wrong one for a
  /// track it has never held would answer 404 for music that is sitting there
  /// ready on the other machine. A plugin's music is resolved by asking the
  /// plugin, which may take a round trip and may hand back something that
  /// expires.
  ///
  /// The player itself learns neither. It is handed one function that answers
  /// "where do I fetch this", and a second that answers "is this worth putting
  /// in a queue" without touching the network at all — which is the same
  /// answer every row on screen is already drawing itself from, so a song the
  /// library shows as playable and a song the player agrees to start cannot
  /// drift apart.
  void _connectPlayerToNetwork() {
    final controller = mobile;

    // A plugin's own streamability answers itself through [catalog], which is
    // provided on both shells regardless of role (see the `MultiProvider`
    // above) — unlike a paired computer's, which only a phone is ever a
    // client of. That split is why this no longer bails out entirely when
    // there is no [MobileController]: a desktop with no paired phone still
    // has to be able to play a song from a plugin library, which is most of
    // what "Liked Music" or any other library page shows once a song has not
    // been downloaded.
    player.playabilityCheck = (track) {
      if (track.isPlayableOffline) return true;
      if (track.isPluginTrack) {
        return catalog.pluginFor(track)?.isStreamable ?? false;
      }
      // A phone asks its own registry first, exactly as it always has. A
      // desktop has no `MobileController` to ask at all — but it may still be
      // connected out to another computer's library of its own (see
      // `DesktopController.remoteComputers`), and a song from that library
      // has to be just as playable here as on a phone paired with it.
      return controller?.standingFor(track).isPlayable ??
          desktop?.remoteComputers.standingFor(track).isPlayable ??
          false;
    };

    player.remoteResolver = (track) async {
      if (!track.isPluginTrack) {
        final uri =
            controller?.streamUriFor(track) ??
            desktop?.remoteComputers.streamUriFor(track);
        return uri == null ? null : ResolvedSource(uri: uri);
      }

      try {
        final source = await catalog.resolve(track, video: false);
        final uri = source.uri;
        // A web embed is a page to render, not audio to decode. Null here is
        // the honest answer for the audio engine — the player leaves the song
        // out of the queue rather than opening a source that cannot make
        // sound — and the music-video view is where such a track is played.
        if (uri == null) return null;
        return ResolvedSource(
          uri: uri,
          headers: source.headers,
          expiresAt: source.expiresIn == null
              ? null
              : DateTime.now().add(source.expiresIn!),
          // The length of the audio actually being handed over, when the plugin
          // knew it. It is a different fact from the one on the track — that
          // describes the recording as the catalogue lists it, and a service
          // that says 3:16 for an upload that runs 3:07 is an ordinary event.
          duration: source.duration,
          // The plugin protocol already says which of these `uri` is; letting
          // just_audio re-guess it from the address's extension is how a
          // signed CDN url that doesn't happen to carry one fails to play.
          isHls: source.kind == SwayvePlayableKind.hlsUrl,
          isDash: source.kind == SwayvePlayableKind.dashUrl,
        );
      } on SwayvePluginException {
        // Already described where it matters: the row says the plugin cannot
        // serve this, and the player treats a null as "nothing can play it",
        // which is exactly what has happened.
        return null;
      }
    };

    // Where nonstop goes when the queue runs out and something can say what
    // comes next. Two functions rather than a reference to [catalog], for the
    // reason the two above are: the player keeps knowing nothing about
    // plugins, and the station handle it holds is an opaque object it never
    // looks inside.
    //
    // Nothing here names a plugin. `startRadio` asks whichever of them
    // declared the capability, `Track.canSeedRadio` is the row's own answer
    // about itself, and an app with nothing installed simply never gets a
    // station and keeps the library-shuffle nonstop it always had.
    player.radioOpener = (seed) async {
      if (!seed.canSeedRadio) return null;
      final outcome = await catalog.startRadio(
        seed,
        // What the seed was a row of, when the queue came from a release. A
        // provider may steer the station with it and must work without it.
        context: seed.albumId,
      );
      return outcome.radio;
    };

    player.radioPager = (station, cursor) async {
      final page = await catalog.radioTracks(
        station as PluginRadio,
        cursor: cursor,
      );
      // The catalogue already filed the rows, so what comes back is ids —
      // held rather than copied, for the reason `PluginSearchOutcome.trackIds`
      // gives. The store is where a row's downloaded file, its like and its
      // play count live, so this is where they are picked back up.
      final rows = [for (final id in page.trackIds) ?library.trackById(id)];
      return RadioPage(tracks: rows, cursor: page.cursor);
    };

    // A source that turned out to be dead is dropped from the catalogue's own
    // cache too, or the retry would be handed back the same address.
    player.onSourceFailed = catalog.invalidate;
  }
}

/// Swaps in the reinforced ground when the system asks for high contrast.
///
/// ## Why this is a widget rather than an argument to `MaterialApp`
///
/// High contrast is a `MediaQuery` fact, and there is no `MediaQuery` above
/// `MaterialApp` — `WidgetsApp` is what inserts one. So the theme cannot simply
/// be chosen where `theme:` and `darkTheme:` are handed over, which is three
/// lines further up and one element too high in the tree. This sits in
/// `MaterialApp.builder`, which is the first place below that insertion, and is
/// the same reason the Fluent theme and the window frame already live there.
///
/// It rebuilds the whole `ThemeData` rather than patching slots on the one
/// above it, and that is deliberate: `AppTheme` states around thirty component
/// themes from a ground and an accent, and a version of this that reached in to
/// override the six or seven colours somebody remembered would leave the slider
/// track, the menu border and the scrollbar thumb on the un-reinforced values —
/// which is precisely the failure mode the light theme was built to avoid.
///
/// [AnimatedTheme] rather than [Theme] for the same reason [MusicTheme.lerp]
/// exists at all. `MaterialApp` cross-fades its own theme changes, and a plain
/// `Theme` here would make the one change that arrives *while somebody is
/// looking at the screen* — they toggled the system setting to see what it did
/// — the only change in the product that cuts.
/// Public, unlike everything else private to this file, so that
/// `test/high_contrast_test.dart` can pump it under a `MediaQuery` that says
/// high contrast and check that the ground actually changed. The reinforced
/// palettes being correct is worth nothing if the switch that selects them is
/// never thrown, and that is a failure nothing else in the suite would notice.
class ReinforcedGround extends StatelessWidget {
  const ReinforcedGround({required this.seed, required this.child, super.key});

  /// The colour taken off the record currently playing, or null for the brand.
  /// Normalised again here, because the reinforced grounds raise the accent's
  /// contrast floor from 4.6:1 to 7:1 and so genuinely produce a different
  /// colour from the same seed. See [AccentPalette].
  final Color? seed;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!MediaQuery.highContrastOf(context)) return child;

    final ground = GroundPalette.of(
      Theme.of(context).brightness,
      highContrast: true,
    );
    return AnimatedTheme(
      data: AppTheme.forGround(
        ground,
        accent: AccentPalette.fromTint(seed, ground: ground),
      ),
      child: child,
    );
  }
}

/// Runs one-time startup work after the first frame so the window paints
/// immediately instead of waiting on disk and network.
///
/// It also owns the one fact the splash needs, which is why the splash hangs
/// off this widget rather than off [SwayveApp]: *is the app actually up yet*.
/// Nothing else in the tree knows — `main()` is finished by the time any of
/// this runs, and the shells underneath are written to draw perfectly well
/// while the library is still arriving. [_start] is the only place that can say
/// when the arriving has stopped.
class _Bootstrap extends StatefulWidget {
  const _Bootstrap({
    required this.role,
    required this.child,
    required this.onReady,
  });

  final AppRole role;
  final Widget child;
  final VoidCallback onReady;

  @override
  State<_Bootstrap> createState() => _BootstrapState();
}

class _BootstrapState extends State<_Bootstrap> with WidgetsBindingObserver {
  /// Latched, never cleared. The splash watches this turn true once and is
  /// gone for the life of the process; a later sync or a plugin restarting is
  /// not a reason to see the logo again.
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// A phone leaving the foreground is not a network failure, and must not be
  /// reported as one.
  ///
  /// iOS suspends an app within seconds of it being backgrounded unless it is
  /// playing audio. Whatever transfer was in flight then dies mid-socket, and
  /// the app comes back believing the computer went away. Stopping deliberately
  /// on the way out keeps the partial file, keeps the queue, and turns a failed
  /// sync into a paused one.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Logged before the early return, and for every role, because the lifecycle
    // is the one thing that explains a log with a hole in it. A tester who says
    // "it stopped syncing" and a log that shows `paused` thirty seconds earlier
    // is a solved problem; the same log without this line is an hour of
    // guessing. `inactive` is included — a call banner and the app switcher
    // both produce it, and both are things people do while music is playing.
    Log.debug(LogSubsystem.app, 'Lifecycle', data: {'state': state.name});

    // Anything buffered is written on the way out. A phone that is about to be
    // suspended, killed by the system, or force-quit by somebody who thinks the
    // app has hung is precisely the phone whose last few seconds of log matter
    // most, and the two-second flush timer is not guaranteed to have run.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(Log.flush());
    }

    if (mounted) {
      context.read<PluginCatalog>().setArtworkPaused(
        state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden ||
            state == AppLifecycleState.detached,
      );
    }

    if (!widget.role.isMobile || !mounted) return;
    final mobile = context.read<MobileController>();
    // TEMPORARY DIAGNOSTIC — see PlayerController.logLifecycleSnapshot.
    context.read<PlayerController>().logLifecycleSnapshot(state.name);

    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
        // Music playing means the app stays alive under the audio background
        // mode, and a sync that is genuinely still running should be left to
        // run.
        mobile.handleBackgrounded(
          keepRunning: context.read<PlayerController>().isPlaying,
        );
      case AppLifecycleState.resumed:
        unawaited(mobile.handleForegrounded());
      case AppLifecycleState.inactive:
        // A notification shade, a call banner, the app switcher. Nothing has
        // been suspended yet, and stopping here would interrupt a sync every
        // time someone glanced at a message.
        break;
    }
  }

  Future<void> _start() async {
    widget.onReady();
    if (!mounted) return;

    // Finding the native engine and the current output is independent of the
    // library, so it runs alongside rather than delaying it.
    final sound = context.read<SoundController>();
    final ready = sound.init();

    // Plugins that were left switched on are started again. Without this an
    // enabled plugin is a database row and nothing else after a cold launch —
    // it reads as on in Settings, supplies no search results and plays
    // nothing. Alongside the library rather than before it, for the same
    // reason the sound engine is: a plugin that is slow to start must not hold
    // up a library that is already on disk.
    final pluginsReady = context.read<PluginManager>().restore();

    try {
      if (widget.role.isDesktop) {
        await context.read<DesktopController>().init();
      } else {
        await context.read<MobileController>().init();
      }
    } catch (error, stack) {
      // The app is up; one of its two halves is not. That distinction is the
      // whole of what the person needs, and it is not what the exception says.
      //
      // This branch is reached by a sync engine that could not open its
      // outbox, a server socket already taken, a library folder that has gone
      // — all of which arrive as text nobody outside this repository can read.
      // The sentence below says the one true thing that is also actionable:
      // everything already on this device still plays, so nothing is lost by
      // carrying on. The exception itself goes where exceptions go.
      Log.error(
        LogSubsystem.app,
        'Controller failed to start',
        data: {'role': widget.role.name},
        error: error,
        stack: stack,
      );
      if (!mounted) return;
      showAppMessage(
        context,
        widget.role.isDesktop
            ? "Swayve couldn't finish starting up. Your library is still here, "
                  'but sharing it may not work until you reopen the app.'
            : "Swayve couldn't finish starting up. Anything already on this "
                  'phone still plays; connecting to a computer may not work '
                  'until you reopen the app.',
        isError: true,
      );
    }

    await Future.wait([ready, pluginsReady]);
    if (!mounted) return;

    // Everything that had to happen before this app is itself has happened, so
    // the splash may leave. Set even if the controller above threw: a startup
    // that failed has already said so in a message, and holding the logo over
    // the top of that message would hide the one thing worth reading.
    setState(() => _ready = true);

    // Long enough for the splash to finish dissolving. The listening test is a
    // full-screen route, and pushing one underneath a launch animation would
    // have it fade *in* to a screen that was already there. This is the only
    // launch in the life of an install where the two can collide, which is
    // exactly the kind of once-ever oddity nobody would think to look for.
    await Future<void>.delayed(SplashGate.exitDuration);
    if (!mounted) return;

    await _introduceTheApp();
    if (!mounted) return;

    await _offerTheListeningTest(sound);
    if (!mounted) return;

    await _announceThisVersion();
  }

  /// Says what this launch found out about its own version, if anything.
  ///
  /// Last in the startup sequence, after the introduction and the listening
  /// test, and that ordering is the whole of its manners: this is the least
  /// important thing that can happen on a launch, and a snack bar about
  /// versions sliding under a first-run introduction would be an interruption
  /// nobody asked for. By this point the app is up, the shell is on screen,
  /// and there is nothing left to be in the way of.
  ///
  /// Both outcomes are one sentence and no decision. "Something newer exists"
  /// carries the button to go and get it, because a message about a download
  /// that leaves somebody to find the download themselves is not much of a
  /// message. "This is the newest" carries confetti, and is the only place in
  /// the product that celebrates anything — see [LaunchUpdateNotice] for why
  /// the successful case is the one worth showing.
  Future<void> _announceThisVersion() async {
    final notice = LaunchUpdateNotice(database: context.read<AppDatabase>());

    // Asked once, on the first launch of an install, and never again either
    // way. The switch has always been off by default and stays that way —
    // this is the app putting the question rather than answering it for
    // anybody, and it is the difference between a feature that exists and a
    // feature that reaches people. See [LaunchUpdateNotice.hasNeverBeenAsked]
    // for why a fresh install is so much commoner here than it looks.
    if (notice.hasNeverBeenAsked) {
      final allowed = await showAdaptiveConfirm(
        context,
        title: 'Tell you about new versions?',
        message:
            'Swayve can ask GitHub what the newest release is when it starts, '
            'and offer to install it. It sends nothing about you or your '
            'music — no account, no device id, nothing about your library — '
            'and it is the only thing in the app that reaches the internet on '
            'its own. You can change this any time in Settings → About.',
        confirmLabel: 'Yes, check',
        cancelLabel: 'No thanks',
      );
      if (!mounted) return;
      notice.recordAnswer(allowed: allowed);
      if (!allowed) return;
    }

    final announcement = await notice.check();
    if (!mounted) return;

    switch (announcement.notice) {
      case LaunchNotice.silent:
        return;

      case LaunchNotice.confirmedLatest:
        Log.info(
          LogSubsystem.app,
          'Confirmed as the newest published release',
          data: {'version': kAppVersion},
        );
        showConfettiBurst(context);
        showAppMessage(
          context,
          "You're on Swayve $kAppVersion — the newest release.",
        );

      case LaunchNotice.updateAvailable:
        final release = announcement.release!;
        Log.info(
          LogSubsystem.app,
          'A newer release is available',
          data: {'have': kAppVersion, 'published': release.version},
        );
        showAppMessage(
          context,
          '${release.name} is out. You have $kAppVersion.',
          actionLabel: 'Get it',
          // The updater, not the browser. The message is the only place most
          // people will ever see this release named, so the button behind it
          // has to be the one that actually installs it — sending them to a
          // download page from here is how an update that the app could have
          // carried out itself becomes a chore nobody finishes.
          onAction: () => showUpdateSheet(context, release: release),
        );
    }
  }

  /// The first launch of an install, and the only one that gets an
  /// explanation.
  ///
  /// Placed here, after the splash has finished dissolving, for the reason the
  /// delay above already exists: [SplashGate] holds an [AbsorbPointer] over the
  /// whole screen while it is on, so a route pushed underneath it is a screen
  /// nobody can tap. It is also the right *narrative* position — the mark
  /// assembles itself, the ground travels from blue to magenta, and the first
  /// page of the introduction opens out of the same blue. The two read as one
  /// arrival rather than as an animation followed by a form.
  ///
  /// Before the listening test, which is documented as deliberately not for a
  /// brand-new install and bails on an empty library anyway — so on the one
  /// launch where both could fire, the ordering costs nothing and the
  /// introduction wins.
  ///
  /// Awaited, and that is the whole of the "never hold the app hostage" rule
  /// as it appears in this file: the future completes when somebody *leaves*
  /// the introduction, by any route — skipping, choosing a source, or the back
  /// gesture — and never waits on the pairing, plugin or import flow they may
  /// have opened from it. Backing out of pairing lands in the working app, not
  /// at the start of an introduction they have already been through.
  ///
  /// Desktop gets the same two thesis pages and a different ending: a
  /// computer only ever has one source, so [showDesktopIntro] replaces the
  /// phone's three-way chooser with a single "let's find your music" that
  /// opens [openSetup] — see `showDesktopIntro`'s own doc for why that is not
  /// just `SourceChoice` again.
  ///
  /// A desktop that already has a folder is never shown it at all. This flag
  /// did not exist before the desktop half of the introduction did, so every
  /// existing desktop install reads as "never introduced" the first time this
  /// build runs — and a library that is already sitting there does not need
  /// "let's find your music" said to it, only the app it already has. Marked
  /// seen rather than left to ask again next launch, because the honest
  /// reading is that this person was onboarded already, just by an older
  /// build that had nothing to show them.
  Future<void> _introduceTheApp() async {
    final database = context.read<AppDatabase>();
    if (!introNeeded(database)) return;

    if (widget.role.isDesktop && context.read<DesktopController>().hasFolder) {
      markIntroSeen(database);
      return;
    }

    Log.info(LogSubsystem.ui, 'First-launch introduction shown');
    if (widget.role.isMobile) {
      await showIntro(
        context,
        // Closures rather than tearoffs, and the reason is load-bearing: the
        // introduction pops itself before opening a destination, so a context
        // handed out from inside the flow would be dead by the time the
        // destination used it. These capture this one, which outlives it.
        onImportFromPhone: () => openImportMusic(context),
        onConnectComputer: () => pairAndSync(context),
        onExplorePlugins: () => addPlugin(context),
      );
    } else {
      await showDesktopIntro(context, onFindMusic: () => openSetup(context));
    }
  }

  /// Offers the listening test once, on the first launch where it could
  /// possibly be useful.
  ///
  /// Deliberately not on the very first run. A brand-new install opens on
  /// pairing a phone or choosing a music folder, and interrupting that with
  /// "let's spend two minutes deciding how this should sound" would be asking
  /// somebody to judge an app they have not heard yet. The test is worth taking
  /// once there is music to play it with, which is the launch after the library
  /// arrives — so that is when it appears.
  ///
  /// It is offered exactly once either way. Whatever they do with it, including
  /// closing it immediately, counts as answered: an onboarding step that keeps
  /// coming back is a nag, and this one is entirely optional.
  Future<void> _offerTheListeningTest(SoundController sound) async {
    if (sound.isTuned || !sound.hasEngine) return;
    if (context.read<LibraryStore>().isEmpty) return;

    sound.markTuned();
    await AppNavigator.openSoundTuner(context);
  }

  @override
  Widget build(BuildContext context) =>
      SplashGate(ready: _ready, child: widget.child);
}

/// Shown when the app can't start at all — a broken database or an
/// inaccessible storage directory.
class StartupErrorApp extends StatelessWidget {
  const StartupErrorApp({super.key});

  /// What somebody holding the phone is told.
  ///
  /// It used to be the exception. That was honest and useless in equal
  /// measure: `FileSystemException: Cannot open file, path = '…' (OS Error:
  /// No space left on device)` names the fault precisely and answers none of
  /// the three questions the person actually has — what happened, whether
  /// their music is gone, and what to try. The exception is not lost; it goes
  /// to the crash file, which is what the Diagnostics export reads and what
  /// gets handed to a developer.
  ///
  /// The last sentence is the one that has to be here rather than in a log. If
  /// somebody's answer to a broken app is to reinstall it, they should know
  /// before they do it that reinstalling is what takes the library with it.
  static const _message =
      "Swayve couldn't open its library on this device. Closing it completely "
      'and opening it again usually fixes this. If it keeps happening, '
      'reinstalling will clear what is stored here — including any music '
      'already on this device.';

  @override
  Widget build(BuildContext context) {
    // Both grounds, following the system. This screen appears when the database
    // could not be opened, which is precisely the case where the saved theme
    // preference cannot be read — so the platform's own answer is the only one
    // available, and it is a better one than defaulting to dark on a machine
    // that is set to light.
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      home: Scaffold(
        body: const EmptyState(
          headline: "Couldn't\nstart.",
          message: _message,
          tone: EmptyTone.error,
        ),
      ),
    );
  }
}
