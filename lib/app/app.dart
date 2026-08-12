import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/database/app_database.dart';
import '../core/models/sync_status.dart';
import '../core/networking/protocol.dart';
import '../core/services/app_role.dart';
import '../core/services/library_store.dart';
import '../core/services/player_controller.dart';
import '../core/widgets/adaptive.dart';
import '../core/widgets/common.dart';
import '../desktop/desktop_controller.dart';
import '../mobile/mobile_controller.dart';
import 'shell/desktop_shell.dart';
import 'shell/mobile_shell.dart';
import 'theme/app_theme.dart';
import 'theme/tokens.dart';

/// Root widget. Wires the object graph and picks the shell for this device.
class MusicSyncApp extends StatelessWidget {
  const MusicSyncApp({
    required this.role,
    required this.database,
    required this.library,
    required this.player,
    this.desktop,
    this.mobile,
    super.key,
  });

  final AppRole role;
  final AppDatabase database;
  final LibraryStore library;
  final PlayerController player;
  final DesktopController? desktop;
  final MobileController? mobile;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<AppRole>.value(value: role),
        Provider<AppDatabase>.value(value: database),
        ChangeNotifierProvider<LibraryStore>.value(value: library),
        ChangeNotifierProvider<PlayerController>.value(value: player),
        if (desktop != null)
          ChangeNotifierProvider<DesktopController>.value(value: desktop!),
        if (mobile != null)
          ChangeNotifierProvider<MobileController>.value(value: mobile!),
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
        builder: (context, child) {
          // iOS Dynamic Type can more than double text size. Honouring it
          // fully would break rows and bars that have to stay a fixed height
          // to hold artwork; ignoring it would be worse. Clamping to 1.3
          // keeps larger-text settings working while the chrome still fits.
          final scaler = MediaQuery.textScalerOf(context).clamp(
            minScaleFactor: 1,
            maxScaleFactor: 1.3,
          );
          return MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: scaler),
            child: child ?? const SizedBox.shrink(),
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

class _BootstrapState extends State<_Bootstrap> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  Future<void> _start() async {
    widget.onReady();
    if (!mounted) return;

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
          icon: Icons.warning_amber_rounded,
          tone: EmptyStateTone.error,
          title: "Music Sync couldn't start",
          message: message,
        ),
      ),
    );
  }
}
