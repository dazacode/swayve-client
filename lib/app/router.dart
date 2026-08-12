import 'package:flutter/cupertino.dart';

import '../core/models/collections.dart';
import '../features/albums/album_detail_screen.dart';
import '../features/artists/artist_detail_screen.dart';
import '../features/pairing/pairing_screen.dart';
import '../features/player/now_playing_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/settings/sound_settings_screen.dart';
import 'theme/platform.dart';
import 'theme/tokens.dart';

/// Navigation helpers.
///
/// The app has one tabbed shell plus a handful of pushed detail pages, so a
/// full routing package would add ceremony without buying anything. These
/// helpers keep transitions consistent instead.
abstract final class AppNavigator {
  // Deliberately the *nearest* navigator, not the root one. On the desktop each
  // sidebar destination owns a navigator, so pushing here routes inside the
  // content pane and leaves the sidebar and the player bar in place. The phone
  // has no nested navigator, so the nearest one is the root one and nothing
  // changes there.

  static Future<void> openAlbum(BuildContext context, Album album) {
    return Navigator.of(context).push(
      _slideRoute((_) => AlbumDetailScreen(albumKey: album.key)),
    );
  }

  static Future<void> openArtist(BuildContext context, Artist artist) {
    return Navigator.of(context).push(
      _slideRoute((_) => ArtistDetailScreen(artistKey: artist.key)),
    );
  }

  static Future<void> openNowPlaying(BuildContext context) {
    return Navigator.of(context).push(
      _sheetRoute((_) => const NowPlayingScreen()),
    );
  }

  static Future<void> openSettings(BuildContext context) {
    return Navigator.of(context).push(
      _slideRoute((_) => const SettingsScreen()),
    );
  }

  static Future<void> openSound(BuildContext context) {
    return Navigator.of(context).push(
      _slideRoute((_) => const SoundSettingsScreen()),
    );
  }

  static Future<void> openPairing(BuildContext context) {
    return Navigator.of(context).push(
      _sheetRoute((_) => const PairingScreen()),
    );
  }

  const AppNavigator._();
}

/// Horizontal push used for drilling into a collection.
///
/// On Apple platforms this is a real [CupertinoPageRoute], which brings the
/// parallax and — far more importantly — the interactive back-swipe. Dragging
/// from the left edge to go back is not decoration on iOS; it is how people
/// navigate, and an app without it feels broken in the hand however good it
/// looks.
Route<void> _slideRoute(WidgetBuilder builder) {
  if (AppPlatform.isCupertino) {
    return CupertinoPageRoute<void>(builder: builder);
  }
  return _fadeSlideRoute(builder);
}

PageRouteBuilder<void> _fadeSlideRoute(WidgetBuilder builder) {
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
///
/// iOS 13 onwards presents these as a card that slides up over a shrinking,
/// rounded parent and is dismissed by dragging down. `CupertinoSheetRoute`
/// gives exactly that, including the drag, which is how anyone on an iPhone
/// will instinctively try to close the player.
Route<void> _sheetRoute(WidgetBuilder builder) {
  if (AppPlatform.isCupertino) {
    return CupertinoSheetRoute<void>(
      // The sheet hands down a controller so its drag-to-dismiss and the
      // content's own scrolling cooperate: you can only drag the sheet away
      // once the content is scrolled to the top, which is what stops a flick
      // through the queue from throwing the whole player off screen.
      scrollableBuilder: (context, controller) => SheetScrollController(
        controller: controller,
        child: Builder(builder: builder),
      ),
    );
  }
  return _slideUpRoute(builder);
}

/// Carries a presenting sheet's [ScrollController] down to whatever scrolls
/// inside it. Absent — and therefore null — on every other platform.
class SheetScrollController extends InheritedWidget {
  const SheetScrollController({
    required this.controller,
    required super.child,
    super.key,
  });

  final ScrollController controller;

  static ScrollController? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<SheetScrollController>()
      ?.controller;

  @override
  bool updateShouldNotify(SheetScrollController oldWidget) =>
      oldWidget.controller != controller;
}

PageRouteBuilder<void> _slideUpRoute(WidgetBuilder builder) {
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
