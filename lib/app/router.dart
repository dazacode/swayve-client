import 'package:flutter/material.dart';

import '../core/models/collections.dart';
import '../features/albums/album_detail_screen.dart';
import '../features/artists/artist_detail_screen.dart';
import '../features/pairing/pairing_screen.dart';
import '../features/player/now_playing_screen.dart';
import '../features/settings/settings_screen.dart';
import 'theme/tokens.dart';

/// Navigation helpers.
///
/// The app has one tabbed shell plus a handful of pushed detail pages, so a
/// full routing package would add ceremony without buying anything. These
/// helpers keep transitions consistent instead.
abstract final class AppNavigator {
  static Future<void> openAlbum(BuildContext context, Album album) {
    return Navigator.of(context, rootNavigator: true).push(
      _slideRoute((_) => AlbumDetailScreen(albumKey: album.key)),
    );
  }

  static Future<void> openArtist(BuildContext context, Artist artist) {
    return Navigator.of(context, rootNavigator: true).push(
      _slideRoute((_) => ArtistDetailScreen(artistKey: artist.key)),
    );
  }

  static Future<void> openNowPlaying(BuildContext context) {
    return Navigator.of(context, rootNavigator: true).push(
      _sheetRoute((_) => const NowPlayingScreen()),
    );
  }

  static Future<void> openSettings(BuildContext context) {
    return Navigator.of(context, rootNavigator: true).push(
      _slideRoute((_) => const SettingsScreen()),
    );
  }

  static Future<void> openPairing(BuildContext context) {
    return Navigator.of(context, rootNavigator: true).push(
      _sheetRoute((_) => const PairingScreen()),
    );
  }

  const AppNavigator._();
}

/// Horizontal push used for drilling into a collection.
PageRouteBuilder<void> _slideRoute(WidgetBuilder builder) {
  return PageRouteBuilder<void>(
    transitionDuration: AppMotion.normal,
    reverseTransitionDuration: AppMotion.fast,
    pageBuilder: (context, animation, _) => builder(context),
    transitionsBuilder: (context, animation, _, child) {
      final curved = CurvedAnimation(parent: animation, curve: AppMotion.curve);
      return FadeTransition(
        opacity: curved,
        child: SlideTransition(
          position: Tween(
            begin: const Offset(0.03, 0),
            end: Offset.zero,
          ).animate(curved),
          child: child,
        ),
      );
    },
  );
}

/// Vertical present used for Now Playing and pairing — they're modal moments.
PageRouteBuilder<void> _sheetRoute(WidgetBuilder builder) {
  return PageRouteBuilder<void>(
    transitionDuration: AppMotion.slow,
    reverseTransitionDuration: AppMotion.normal,
    opaque: false,
    pageBuilder: (context, animation, _) => builder(context),
    transitionsBuilder: (context, animation, _, child) {
      final curved =
          CurvedAnimation(parent: animation, curve: AppMotion.emphasized);
      return SlideTransition(
        position: Tween(
          begin: const Offset(0, 1),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      );
    },
  );
}
