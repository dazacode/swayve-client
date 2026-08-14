import 'dart:async';

import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/database/app_database.dart';
import '../core/services/accent_controller.dart';
import '../core/models/sync_status.dart';
import '../core/networking/protocol.dart';
import '../core/services/app_paths.dart';
import '../core/services/app_role.dart';
import '../core/services/library_store.dart';
import '../core/services/player_controller.dart';
import '../core/services/sound_controller.dart';
import '../core/services/theme_controller.dart';
import '../core/services/window_frame.dart';
// The old `EmptyState` is on its way out — the design system's version is
// typographic rather than icon-led. Hidden rather than removed because the
// screens that still use it haven't been migrated yet.
import '../core/widgets/common.dart' hide EmptyState;
import '../design/design.dart';
import '../desktop/desktop_controller.dart';
import '../desktop/metadata/artist_service.dart';
import '../desktop/metadata/metadata_service.dart';
import '../mobile/mobile_controller.dart';
import 'router.dart';
import 'shell/desktop_shell.dart';
import 'shell/mobile_shell.dart';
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
        // WinUI's controls need their own translations — the navigation view's
        // tooltips, the dialogs' default labels. MaterialApp keeps its own
        // delegates alongside this one.
        localizationsDelegates: const [fluent.FluentLocalizations.delegate],
        builder: (context, child) {
          // iOS Dynamic Type can more than double text size. Honouring it
          // fully would break rows and bars that have to stay a fixed height
          // to hold artwork; ignoring it would be worse. Clamping to 1.3
          // keeps larger-text settings working while the chrome still fits.
          final scaler = MediaQuery.textScalerOf(context).clamp(
            minScaleFactor: 1,
            maxScaleFactor: 1.3,
          );
          Widget content = child ?? const SizedBox.shrink();

          // Windows draws with WinUI's controls, which need their theme above
          // them. It sits inside MaterialApp rather than replacing it: the
          // screens either half of the app shares are built on Material, and a
          // FluentApp would leave them without the ancestor they require.
          if (AppPlatform.isFluent) {
            // Both halves are read out of the Material theme rather than out of
            // this widget's arguments, and that is what keeps them honest under
            // `ThemeMode.system`: this closure runs below `MaterialApp`, so
            // `Theme.of` has already resolved which of the two themes the
            // platform actually chose. Passing `mode` down and branching on it
            // here would leave WinUI dark on a light machine every time the
            // setting said "system".
            final theme = Theme.of(context);
            content = fluent.FluentTheme(
              data: buildFluentTheme(
                accent: theme.colorScheme.primary,
                ground: GroundPalette.of(theme.brightness),
              ),
              child: content,
            );
          }

          return WindowFrame(
            // Windows only, and here rather than higher up for the same reason
            // the Fluent theme is here: this closure is below `MaterialApp`, so
            // the ground it reads is the one that was actually chosen rather
            // than the setting that asked for it.
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: scaler),
              child: content,
            ),
          );
        },
        home: _Bootstrap(
          role: role,
          onReady: _connectPlayerToNetwork,
          child: role.isDesktop ? const DesktopShell() : const MobileShell(),
        ),
    );
  }

  /// Lets the player fall back to streaming from a connected computer for songs
  /// that haven't finished downloading. Local files always win.
  void _connectPlayerToNetwork() {
    final controller = mobile;
    if (controller == null) return;

    player.remoteResolver = (track) {
      final server = controller.server;
      if (server == null || controller.link != LinkState.connected) return null;
      return apiUri(
        server.baseUri(),
        ApiRoutes.trackAudio(track.id),
        token: server.token,
      );
    };
  }
}

/// Runs one-time startup work after the first frame so the window paints
/// immediately instead of waiting on disk and network.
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
    if (!widget.role.isMobile || !mounted) return;
    final mobile = context.read<MobileController>();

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

    try {
      if (widget.role.isDesktop) {
        await context.read<DesktopController>().init();
      } else {
        await context.read<MobileController>().init();
      }
    } catch (error) {
      if (!mounted) return;
      showAppMessage(context, 'Startup problem: $error', isError: true);
    }

    await ready;
    if (!mounted) return;
    await _offerTheListeningTest(sound);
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
  Widget build(BuildContext context) => widget.child;
}

/// Shown when the app can't start at all — a broken database or an
/// inaccessible storage directory.
class StartupErrorApp extends StatelessWidget {
  const StartupErrorApp({required this.message, super.key});

  final String message;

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
        body: EmptyState(
          headline: "Couldn't\nstart.",
          message: message,
          tone: EmptyTone.error,
        ),
      ),
    );
  }
}
