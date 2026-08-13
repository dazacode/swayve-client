import 'dart:async';

import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/database/app_database.dart';
import '../core/models/sync_status.dart';
import '../core/networking/protocol.dart';
import '../core/services/app_paths.dart';
import '../core/services/app_role.dart';
import '../core/services/library_store.dart';
import '../core/services/player_controller.dart';
import '../core/services/sound_controller.dart';
// The old `EmptyState` is on its way out — the design system's version is
// typographic rather than icon-led. Hidden rather than removed because the
// screens that still use it haven't been migrated yet.
import '../core/widgets/common.dart' hide EmptyState;
import '../design/design.dart';
import '../desktop/desktop_controller.dart';
import '../desktop/metadata/artist_service.dart';
import '../desktop/metadata/metadata_service.dart';
import '../mobile/mobile_controller.dart';
import 'shell/desktop_shell.dart';
import 'shell/mobile_shell.dart';
import 'theme/fluent.dart';
import 'theme/platform.dart';

/// Root widget. Wires the object graph and picks the shell for this device.
class MusicSyncApp extends StatelessWidget {
  const MusicSyncApp({
    required this.role,
    required this.database,
    required this.library,
    required this.player,
    required this.sound,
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
      child: MaterialApp(
        title: 'Music Sync',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.dark(),
        themeMode: ThemeMode.dark,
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
            content = fluent.FluentTheme(
              data: buildFluentTheme(),
              child: content,
            );
          }

          return MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: scaler),
            child: content,
          );
        },
        home: _Bootstrap(
          role: role,
          onReady: _connectPlayerToNetwork,
          child: role.isDesktop ? const DesktopShell() : const MobileShell(),
        ),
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

    // Finding the native effect and the current output is independent of the
    // library, so it runs alongside rather than delaying it.
    unawaited(context.read<SoundController>().init());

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
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.dark(),
      home: Scaffold(
        backgroundColor: AppColors.canvas,
        body: EmptyState(
          headline: "Couldn't\nstart.",
          message: message,
          tone: EmptyTone.error,
        ),
      ),
    );
  }
}
