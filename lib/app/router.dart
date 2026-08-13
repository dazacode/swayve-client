import 'package:flutter/cupertino.dart';

import '../core/models/collections.dart';
import '../core/models/track.dart';
import '../features/albums/album_detail_screen.dart';
import '../features/artists/artist_detail_screen.dart';
import '../features/metadata/album_editor_screen.dart';
import '../features/metadata/artist_editor_screen.dart';
import '../features/metadata/track_editor_screen.dart';
import '../features/pairing/pairing_screen.dart';
import '../features/settings/download_settings_screen.dart';
import '../features/player/now_playing_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/settings/sound_settings_screen.dart';
import '../features/sync/mobile_sync_screen.dart';
import '../design/design.dart';
import 'theme/platform.dart';

/// Navigation helpers.
///
/// The app has one tabbed shell plus a handful of pushed detail pages, so a
/// full routing package would add ceremony without buying anything. These
/// helpers keep transitions consistent instead.
abstract final class AppNavigator {
  // Two kinds of destination, and the difference is whether the chrome
  // survives.
  //
  // An album, an artist, settings — those route *inside* the shell, so the
  // player and the tabs stay exactly where they were. That is what [_push]
  // does. Now Playing and pairing are modal moments that deliberately cover
  // everything, so they go to the root navigator instead.

  static Future<void> openAlbum(BuildContext context, Album album) {
    return _push(context, _slideRoute((_) => AlbumDetailScreen(albumKey: album.key)));
  }

  static Future<void> openArtist(BuildContext context, Artist artist) {
    return _push(
      context,
      _slideRoute((_) => ArtistDetailScreen(artistKey: artist.key)),
    );
  }

  static Future<void> openSettings(BuildContext context) {
    return _push(context, _slideRoute((_) => const SettingsScreen()));
  }

  static Future<void> openSound(BuildContext context) {
    return _push(context, _slideRoute((_) => const SoundSettingsScreen()));
  }

  static Future<void> openDownloads(BuildContext context) {
    return _push(context, _slideRoute((_) => const DownloadSettingsScreen()));
  }

  /// The metadata editor for one album. Desktop only — the computer owns the
  /// library, so it is the only place a correction can be made.
  static Future<void> openAlbumEditor(BuildContext context, Album album) {
    return _push(context, _slideRoute((_) => AlbumEditorScreen(albumKey: album.key)));
  }

  /// The details behind one artist — their name, their photograph and what is
  /// written about them. Desktop only, for the same reason as the others.
  static Future<void> openArtistEditor(BuildContext context, Artist artist) {
    return _push(
      context,
      _slideRoute((_) => ArtistEditorScreen(artistKey: artist.key)),
    );
  }

  /// The same, for one song. Desktop only, for the same reason.
  ///
  /// Separate from the album editor rather than a section inside it: fixing one
  /// misnamed file is the common case, and it should not mean opening a screen
  /// that offers to rewrite the eleven songs around it.
  static Future<void> openTrackEditor(BuildContext context, Track track) {
    return _push(
      context,
      _slideRoute((_) => TrackEditorScreen(trackId: track.id)),
    );
  }

  static Future<void> openSync(BuildContext context) {
    return _push(context, _slideRoute((_) => const MobileSyncScreen()));
  }

  /// Opens the pairing screen, resolving to true if a computer was paired.
  ///
  /// The answer matters: pairing is the one moment where it is worth asking how
  /// this phone should sync, and the caller cannot know whether that moment
  /// arrived without being told.
  static Future<bool> openPairing(BuildContext context) async {
    final paired = await Navigator.of(context, rootNavigator: true).push<bool>(
      _sheetRoute<bool>((_) => const PairingScreen()),
    );
    return paired ?? false;
  }

  /// True while the full player is on screen.
  static bool get isNowPlayingOpen => _nowPlayingOpen;
  static bool _nowPlayingOpen = false;

  /// Raises the full player over everything.
  ///
  /// Guarded against opening twice, which is not a theoretical worry: the queue
  /// inside the player can start a track, and starting a track is what opens
  /// the player. Without this you would end up looking at the second copy of a
  /// screen you were already on.
  static Future<void> openNowPlaying(BuildContext context) async {
    if (_nowPlayingOpen) return;
    _nowPlayingOpen = true;
    try {
      await Navigator.of(context, rootNavigator: true).push(
        _sheetRoute<void>((_) => const NowPlayingScreen()),
      );
    } finally {
      _nowPlayingOpen = false;
    }
  }

  /// Pushes [route] into the shell, getting whatever is covering it out of the
  /// way first.
  ///
  /// The second half is what makes "go to album" work from inside the player:
  /// the sheet is dismissed and the album arrives in the tab underneath, with
  /// the mini player still there — rather than the album appearing on top of a
  /// player that is somehow still open behind it.
  ///
  /// Falls back to the nearest navigator when no shell has registered one,
  /// which is the desktop, where each sidebar destination owns its own.
  static Future<void> _push(BuildContext context, Route<void> route) {
    final shell = ShellNavigation.current;
    if (shell == null) return Navigator.of(context).push(route);

    final root = Navigator.of(context, rootNavigator: true);
    if (root.canPop()) root.popUntil((entry) => entry.isFirst);
    return shell.push(route);
  }

  const AppNavigator._();
}

/// The navigator belonging to whichever tab is showing.
///
/// [MobileShell] registers itself here so that a screen presented *over* the
/// shell can still send someone into it. Null on the desktop, which has no
/// single "current" navigator to speak of — each sidebar destination owns one
/// and the one you want is always the nearest.
abstract final class ShellNavigation {
  static NavigatorState? Function()? _resolver;
  static void Function(int index)? _tabSelector;

  /// Called by the shell as it builds. Passing null unregisters.
  static void register(NavigatorState? Function()? resolver) {
    _resolver = resolver;
  }

  static NavigatorState? get current => _resolver?.call();

  /// Lets the phone's shell be told which tab to show.
  ///
  /// Registered by [MobileShell] and by nothing else. Null on the desktop,
  /// which has no tabs to move between.
  static void registerTabs(void Function(int index)? selector) {
    _tabSelector = selector;
  }

  /// The phone's tabs, in the order the bar draws them.
  static const int homeTab = 0;
  static const int libraryTab = 1;
  static const int searchTab = 2;

  /// Shows [index], returning false when there is no tabbed shell to show it
  /// in — the desktop, or a screen under test.
  ///
  /// Sending someone to a *tab* rather than pushing that tab's screen matters
  /// more than it sounds. The library is a place in this app, not a page: push
  /// it and there are suddenly two libraries, the pushed one in front and the
  /// real one still sitting behind its own tab, each with its own scroll
  /// position and neither aware of the other.
  static bool goToTab(int index) {
    final selector = _tabSelector;
    if (selector == null) return false;
    selector(index);
    return true;
  }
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
    transitionDuration: AppMotion.standard,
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
Route<T> _sheetRoute<T>(WidgetBuilder builder) {
  if (AppPlatform.isCupertino) {
    return CupertinoSheetRoute<T>(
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
  return _slideUpRoute<T>(builder);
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

PageRouteBuilder<T> _slideUpRoute<T>(WidgetBuilder builder) {
  return PageRouteBuilder<T>(
    // The mini player opening into Now Playing is the one place in the product
    // that earns the long duration — it is a shared-element move, and the
    // artwork has to be readable as the same object throughout.
    transitionDuration: AppMotion.expressive,
    reverseTransitionDuration: AppMotion.standard,
    opaque: false,
    pageBuilder: (context, animation, _) => builder(context),
    transitionsBuilder: (context, animation, _, child) {
      final curved =
          CurvedAnimation(parent: animation, curve: AppMotion.entrance);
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
