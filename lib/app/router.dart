import 'package:cupertino_ui/cupertino_ui.dart';
// One name only. This file is otherwise built against `cupertino_ui`, and a
// wholesale Material import would shadow half of it; all that is wanted from
// Material here is the route that reads `PageTransitionsTheme`.
import 'package:material_ui/material_ui.dart' show MaterialPageRoute;
import 'package:provider/provider.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart' show SwayvePlaylist;

import '../mobile/mobile_controller.dart';

import '../core/models/collections.dart';
import '../core/models/music_library.dart';
import '../core/models/track.dart';
import '../core/native/chrome_bridge.dart';
import '../core/utils/touch.dart';
import 'shell/chrome_policy.dart';
import '../features/albums/album_detail_screen.dart';
import '../features/albums/albums_screen.dart';
import '../features/artists/artist_detail_screen.dart';
import '../features/artists/artists_screen.dart';
import '../features/explore/explore_screen.dart';
import '../features/explore/libraries_screen.dart';
import '../features/explore/library_detail_screen.dart';
import '../features/explore/playlist_detail_screen.dart';
import '../features/library/liked_songs_screen.dart';
import '../features/metadata/album_editor_screen.dart';
import '../features/metadata/artist_editor_screen.dart';
import '../features/metadata/track_editor_screen.dart';
import '../features/pairing/pairing_screen.dart';
import '../features/settings/about_settings_screen.dart';
import '../features/settings/appearance_settings_screen.dart';
import '../features/settings/diagnostics_screen.dart';
import '../features/settings/download_settings_screen.dart';
import '../features/settings/library_sync_settings_screen.dart';
import '../features/settings/lookup_settings_screen.dart';
import '../features/settings/lyrics_settings_screen.dart';
import '../features/player/now_playing_screen.dart';
import '../features/settings/plugins_settings_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/settings/sound_settings_screen.dart';
import '../features/settings/this_phone_settings_screen.dart';
import '../features/sound/sound_tuner_screen.dart';
import '../features/sync/desktop_connect_screen.dart';
import '../features/sync/desktop_pairing_screen.dart';
import '../features/sync/library_card_screen.dart';
import '../features/sync/mobile_sync_screen.dart';
import '../design/design.dart';
import 'shell/nav_destination.dart';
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

  /// The two poster pages, and the only two pushes in the app that ask the
  /// native chrome for anything.
  ///
  /// [ChromePresentationKind.focused] takes the tab bar row away and leaves
  /// the mini-player accessory riding where it was. A record's sleeve is the
  /// composition on these screens — that is what the whole poster register is
  /// for — and four tabs across the bottom of it is furniture in front of a
  /// painting. What does *not* go is the playing track: the accessory stays,
  /// because "you should be able to walk the whole library with a song
  /// playing and never lose sight of it" is the rule this shell was built
  /// around, and it does not stop applying because the page got prettier.
  ///
  /// Every other push in this class leaves the chrome alone, which is both
  /// the iOS convention and what Apple's own apps do — a list you tapped into
  /// is not a modal.
  static Future<void> openAlbum(BuildContext context, Album album) =>
      openAlbumKey(context, album.key);

  /// The same page, for a release this library has never held.
  ///
  /// An artist page lists a service's whole discography, and most of it is
  /// records nobody here has played — so there is no [Album] to hand
  /// [openAlbum], because an [Album] in this app is a group of rows in the
  /// track table. `AlbumDetailScreen` has taken a key rather than an object
  /// since plugins arrived, precisely so that it can ask a plugin for a
  /// listing it does not hold (`Track.albumKeyForId`); this is the door to
  /// that, and it keeps such a push on the same chrome and the same transition
  /// as every other album.
  static Future<void> openAlbumKey(BuildContext context, String albumKey) {
    return _push(
      context,
      _slideRoute(
        (_) => AlbumDetailScreen(albumKey: albumKey),
        chrome: ChromePresentationKind.focused,
      ),
    );
  }

  static Future<void> openArtist(BuildContext context, Artist artist) {
    return _push(
      context,
      _slideRoute(
        (_) => ArtistDetailScreen(artistKey: artist.key),
        chrome: ChromePresentationKind.focused,
      ),
    );
  }

  /// Every album in the library, as a page of its own.
  ///
  /// Reached from Explore's "Recently added" heading — the shelf shows the
  /// twenty newest and this is where the other four hundred are. Pushed inside
  /// the shell like an album or an artist, because it is a place in the
  /// library rather than a moment over it.
  static Future<void> openAlbums(BuildContext context) {
    return _push(context, _slideRoute((_) => const AlbumsScreen()));
  }

  /// Every artist, for the same reason and from the same kind of heading.
  static Future<void> openArtists(BuildContext context) {
    return _push(context, _slideRoute((_) => const ArtistsScreen()));
  }

  /// Every song filed under one genre.
  ///
  /// Takes the word rather than a model because there is no genre model to
  /// take: a genre is a string on some of the files, counted at the moment
  /// somebody asks. [GenreScreen] does the counting.
  static Future<void> openGenre(BuildContext context, String genre) {
    return _push(context, _slideRoute((_) => GenreScreen(genre: genre)));
  }

  /// One library — this phone, a computer, or somebody else's collection — on
  /// its own.
  ///
  /// The phone-only half of Explore. Pushed inside the shell rather than
  /// presented over it, exactly as an album is: a library is somewhere you go
  /// in the app, so the tab bar it was reached from stays where it is and the
  /// music keeps playing underneath.
  ///
  /// Takes the [MusicLibrary] rather than its id, and the screen re-resolves it
  /// by id on every build. What is passed is therefore a *fallback* — what the
  /// library looked like when it was tapped — which is what keeps the page
  /// standing when the pairing behind it is forgotten while it is open.
  static Future<void> openLibraryDetail(
    BuildContext context,
    MusicLibrary library,
  ) {
    return _push(
      context,
      _slideRoute((_) => LibraryDetailScreen(library: library)),
    );
  }

  /// Every source this player can reach, and the way to add another one.
  ///
  /// Explore itself only keeps a one-line summary of this — see
  /// `_LibrariesSummaryRow` in `explore_screen.dart` — because Explore's job
  /// is finding music rather than accounting for where it comes from. This is
  /// where that accounting actually lives.
  static Future<void> openLibraries(BuildContext context) {
    return _push(context, _slideRoute((_) => const LibrariesScreen()));
  }

  /// The songs somebody has hearted, as a collection.
  ///
  /// Pushed inside the shell rather than presented over it, like an album and
  /// unlike Now Playing: it is a place in the library, so the tab bar or the
  /// sidebar it was reached from stays exactly where it was and the player keeps
  /// playing underneath. Not a shell destination of its own on either platform —
  /// the phone has three tabs by design and the desktop's sidebar reserves its
  /// destinations for the app's own places, while this is one of *your*
  /// collections. See where each shell puts the way in.
  static Future<void> openLikedSongs(BuildContext context) {
    return _push(context, _slideRoute((_) => const LikedSongsScreen()));
  }

  /// One playlist exposed by a running plugin.
  ///
  /// Playlist ownership and contents stay with the provider; the host only
  /// passes the immutable description into a shared detail surface.
  static Future<void> openPlaylist(
    BuildContext context,
    SwayvePlaylist playlist,
  ) {
    return _push(
      context,
      _slideRoute((_) => PlaylistDetailScreen(playlist: playlist)),
    );
  }

  static Future<void> openPluginPlaylists(
    BuildContext context,
    MusicLibrary library,
  ) {
    return _push(
      context,
      _slideRoute((_) => PlaylistBrowserScreen(library: library)),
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

  /// The Plugins screen: importing bundles and managing what's installed.
  static Future<void> openPlugins(BuildContext context) {
    return _push(context, _slideRoute((_) => const PluginsSettingsScreen()));
  }

  /// The Genius annotations switch and token, and where LRCLIB is explained
  /// as needing neither. Reachable from both platforms, unlike most of the
  /// "looking things up" settings — see `LyricsSettingsScreen`'s own doc
  /// comment for why.
  static Future<void> openLyricsSettings(BuildContext context) {
    return _push(context, _slideRoute((_) => const LyricsSettingsScreen()));
  }

  /// The switches for the three services this app will ask about your music.
  ///
  /// Reachable from both platforms, for the reason `LookupSettingsScreen`'s
  /// doc comment gives: the wordmark lookup it now gates runs on a phone as
  /// well as on a computer, and a switch you cannot get to on the device
  /// doing the looking is not a switch.
  static Future<void> openLookupSettings(BuildContext context) {
    return _push(context, _slideRoute((_) => const LookupSettingsScreen()));
  }

  static Future<void> openAppearance(BuildContext context) {
    return _push(context, _slideRoute((_) => const AppearanceSettingsScreen()));
  }

  static Future<void> openAbout(BuildContext context) {
    return _push(context, _slideRoute((_) => const AboutSettingsScreen()));
  }

  /// What this build is, what it is holding, and what has gone wrong.
  ///
  /// Pushed inside the shell like every other settings screen, which is worth
  /// saying because the temptation with a diagnostics page is to make it modal
  /// — a developer tool over the top of the app rather than a part of it. It
  /// is neither. During a beta somebody is meant to be able to reach this
  /// while a song is still playing, read a number off it, and go back to what
  /// they were doing; a full-screen takeover that stops the music would be a
  /// diagnostic that changes the thing it is measuring.
  static Future<void> openDiagnostics(BuildContext context) {
    return _push(context, _slideRoute((_) => const DiagnosticsScreen()));
  }

  /// Renaming this phone. Mobile only — the desktop's equivalent sits in its
  /// own settings pane rather than behind a push.
  static Future<void> openThisPhone(BuildContext context) {
    return _push(context, _slideRoute((_) => const ThisPhoneSettingsScreen()));
  }

  /// Library reach, sync and Lock Screen progress. Mobile only, for the same
  /// reason.
  static Future<void> openLibrarySync(BuildContext context) {
    return _push(
      context,
      _slideRoute((_) => const LibrarySyncSettingsScreen()),
    );
  }

  /// Raises the listening test over everything.
  ///
  /// Presented rather than pushed, and deliberately: the test asks somebody to
  /// judge what they are hearing, and anything else on screen — a mini player
  /// still showing a different song, a tab bar inviting them elsewhere — is
  /// something for their attention to go to instead. It is a modal moment in
  /// the same sense Now Playing and pairing are.
  static Future<void> openSoundTuner(BuildContext context) {
    return Navigator.of(
      context,
      rootNavigator: true,
    ).push(_sheetRoute<void>((_) => const SoundTunerScreen()));
  }

  /// The metadata editor for one album. Desktop only — the computer owns the
  /// library, so it is the only place a correction can be made.
  static Future<void> openAlbumEditor(BuildContext context, Album album) {
    return _push(
      context,
      _slideRoute((_) => AlbumEditorScreen(albumKey: album.key)),
    );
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

  /// The Library Card screen: generating, showing and saving a shareable
  /// invite. Desktop only, like the metadata editors above — pushed inside
  /// the shell rather than presented over it, because it is a place in the
  /// app somebody may sit on for a while choosing an image, not a moment.
  static Future<void> openLibraryCard(BuildContext context) {
    return _push(context, _slideRoute((_) => const LibraryCardScreen()));
  }

  /// Opens the pairing screen, resolving to true if a library was connected.
  ///
  /// The answer matters: pairing is the one moment where it is worth asking how
  /// this phone should sync, and the caller cannot know whether that moment
  /// arrived without being told.
  ///
  /// Checked against the registry as well as read off the route, because the
  /// route's answer is only as good as the way somebody left the screen. The
  /// success state is presented as an iOS sheet, and a sheet can be flicked
  /// away — which resolves the route with no value at all, since a pop result
  /// cannot be set in advance of the gesture that causes it. Dismissing the
  /// confirmation of a library you have just connected is not a decision to
  /// discard it, so the registry is asked directly rather than a successful
  /// pairing being reported as a cancelled one.
  ///
  /// Mobile-only in practice — both call sites are the phone's — so the
  /// controller is read inside the method rather than at the top of the file,
  /// where the desktop would have to have one.
  static Future<bool> openPairing(BuildContext context) async {
    final mobile = context.read<MobileController>();
    final before = mobile.devices.length;

    final paired = await Navigator.of(
      context,
      rootNavigator: true,
    ).push<bool>(_sheetRoute<bool>((_) => const PairingScreen()));
    if (paired ?? false) return true;
    return mobile.devices.length > before;
  }

  /// The desktop side of the same moment: this computer's own code, shown as
  /// a page rather than a section of Sync. See [DesktopPairingScreen]'s own
  /// doc for why.
  static Future<void> openDesktopPairing(BuildContext context) {
    return Navigator.of(
      context,
      rootNavigator: true,
    ).push<void>(_sheetRoute<void>((_) => const DesktopPairingScreen()));
  }

  /// This computer, as the one doing the connecting: pairing out to another
  /// desktop's library by code, with no camera involved on either end. What
  /// the Libraries screen's "Connect to Another Computer" row opens.
  static Future<void> openDesktopConnect(BuildContext context) {
    return Navigator.of(
      context,
      rootNavigator: true,
    ).push<void>(_sheetRoute<void>((_) => const DesktopConnectScreen()));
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
  static Future<void> openNowPlaying(
    BuildContext context, {
    bool openToLyrics = false,
  }) async {
    if (_nowPlayingOpen) return;
    _nowPlayingOpen = true;
    try {
      await Navigator.of(context, rootNavigator: true).push(
        _sheetRoute<void>(
          (_) => NowPlayingScreen(openToLyrics: openToLyrics),
          // The one sheet in the app that is `immersive` rather than
          // `sheet` — it *is* the player, so the mini player has nothing
          // left to say while it is up.
          chrome: ChromePresentationKind.immersive,
        ),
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
  /// Falls back to the nearest navigator when no shell has registered one.
  /// That used to mean a whole platform — the desktop — and now means a screen
  /// standing on its own under test: both shells register, so in the running
  /// app [ShellNavigation.current] always answers.
  static Future<void> _push(BuildContext context, Route<void> route) {
    final shell = ShellNavigation.current;
    if (shell == null) return Navigator.of(context).push(route);

    final root = Navigator.of(context, rootNavigator: true);
    if (root.canPop()) root.popUntil((entry) => entry.isFirst);
    return shell.push(route);
  }

  const AppNavigator._();
}

/// The navigator belonging to whichever tab — or desktop destination — is
/// showing.
///
/// Both shells register themselves here, so that a screen presented *over* the
/// shell can still send someone into it, and so that a caller which is part of
/// the shell's own chrome can reach the content region at all.
///
/// The desktop was left out of this for a while, on the reasoning that it has
/// no single "current" navigator worth naming: each sidebar destination owns
/// one, and the one you want is always the nearest. Both halves of that were
/// wrong. It does have a current navigator — the selected destination's, which
/// is the only one on screen — and "the nearest" is only the right answer for
/// a caller built *inside* the content region. The sidebar's album rail and
/// the now playing panel's artist link and cards are built beside it, so the
/// nearest navigator to them is the root one, and pushing an album there
/// covered the top bar, the sidebar, the panel and the transport strip.
abstract final class ShellNavigation {
  static Object? _resolverOwner;
  static NavigatorState? Function()? _resolver;
  static Object? _tabOwner;
  static void Function(int index)? _tabSelector;

  /// Called by the shell as it builds, tagged with `owner` — the shell's own
  /// `State` — so a later [unregister] from an already-superseded instance
  /// can't clobber the one that replaced it. See [unregister] for why that
  /// matters: it is not a hypothetical.
  static void register(Object owner, NavigatorState? Function() resolver) {
    _resolverOwner = owner;
    _resolver = resolver;
  }

  /// Called by the shell's dispose. Clears the registration only if `owner`
  /// is still the one currently registered.
  ///
  /// Flutter builds a replacement shell's `initState` before running the
  /// outgoing shell's `dispose` — so when a shell is actually swapped for
  /// another (confirmed live: `MobileShell` remounting once, moments after
  /// the first-launch introduction screen hands off to it), an unguarded
  /// `dispose` would unregister the *new* shell's callbacks right after it
  /// registered them, leaving [current] permanently `null` for the rest of
  /// the process. Checking ownership here is what stops that.
  static void unregister(Object owner) {
    if (_resolverOwner != owner) return;
    _resolverOwner = null;
    _resolver = null;
  }

  static NavigatorState? get current => _resolver?.call();

  /// Whether a shell has registered at all — as opposed to having registered
  /// and then answered `null` (its own navigator not yet attached). Callers
  /// diagnosing why [current] came back `null` need to tell those two apart:
  /// no shell alive at all is a different bug from a shell that is alive but
  /// whose `GlobalKey` hasn't attached.
  static bool get isRegistered => _resolver != null;

  /// Lets whichever shell is running be told which destination to show.
  ///
  /// Both shells register: the phone's three tabs and the desktop's eight
  /// sidebar destinations are the same idea at two sizes. The index space is
  /// the *registering shell's own*, which is why nothing calls the private
  /// selector directly — the two typed entry points below are how a caller
  /// says which shell it is talking about, and each of them only ever runs on
  /// the platform whose numbering it uses.
  static void registerTabs(Object owner, void Function(int index) selector) {
    _tabOwner = owner;
    _tabSelector = selector;
  }

  /// Called by the shell's dispose, for [_tabSelector] — see [unregister]'s
  /// matching note; the same clobber is possible here.
  static void unregisterTabs(Object owner) {
    if (_tabOwner != owner) return;
    _tabOwner = null;
    _tabSelector = null;
  }

  /// The phone's tabs, in the order the bar draws them.
  ///
  /// The three names describe what the phone *is* — a player that remembers
  /// (Home), a collection somebody built (Library), and everything currently
  /// within reach (Explore) — rather than three ways of looking at one
  /// computer's files.
  static const int homeTab = 0;
  static const int libraryTab = 1;
  static const int exploreTab = 2;

  /// Shows a phone tab, returning false when there is no tabbed shell to show
  /// it in — the desktop, or a screen under test.
  ///
  /// Sending someone to a *tab* rather than pushing that tab's screen matters
  /// more than it sounds. The library is a place in this app, not a page: push
  /// it and there are suddenly two libraries, the pushed one in front and the
  /// real one still sitting behind its own tab, each with its own scroll
  /// position and neither aware of the other.
  static bool goToTab(int index) => _select(index);

  /// Shows a desktop destination, for exactly the same reason.
  ///
  /// Home's section headings use it: "Recently played ›" belongs on the Songs
  /// destination, not on a second copy of Songs pushed over Home.
  static bool goToDestination(ShellDestination destination) =>
      _select(destination.index);

  static bool _select(int index) {
    final selector = _tabSelector;
    if (selector == null) return false;
    selector(index);
    return true;
  }
}

/// Horizontal push used for drilling into a collection.
///
/// Three answers, because "how does a page arrive, and how do you leave it" is
/// three different platform conventions rather than one transition with a
/// parameter on it.
///
/// On Apple platforms this is a real [CupertinoPageRoute], which brings the
/// parallax and — far more importantly — the interactive back-swipe. Dragging
/// from the left edge to go back is not decoration on iOS; it is how people
/// navigate, and an app without it feels broken in the hand however good it
/// looks.
///
/// On Android it is a plain [MaterialPageRoute], and the plainness is the whole
/// point. A [PageRouteBuilder] states its own transition and therefore never
/// consults [PageTransitionsTheme] — so the `PredictiveBackPageTransitionsBuilder`
/// that `AppTheme` registers for [TargetPlatform.android] and the
/// `android:enableOnBackInvokedCallback="true"` the manifest declares were both
/// configured correctly and then quietly ignored, every push, since the day
/// they were added. What that costs is not a nicety either: it is the system
/// back gesture showing the page underneath as you drag it, which on Android 14
/// and later is how somebody finds out whether the swipe they have half-made is
/// going to leave the screen or the app. Handing the route back to Material is
/// the only way to have it, because the transition is chosen by the route and
/// the theme can only be read by a route that asks.
///
/// The desktop keeps [_fadeSlideRoute] below. It is what the finished Windows
/// build ships, no PC has a back gesture to predict, and there is nothing here
/// worth risking it for.
///
/// [chrome] is how a pushed page asks the native tab bar for something other
/// than the default, which is to leave it alone. Only the album and artist
/// posters use it — see [ChromePresentationKind.focused] — and they ask here,
/// at the two lines that build them, rather than anywhere inside the screens
/// themselves. See `app/shell/chrome_policy.dart` for what reads the tag.
Route<void> _slideRoute(
  WidgetBuilder builder, {
  ChromePresentationKind? chrome,
}) {
  return ChromePolicy.tag(_slideRouteFor(builder), chrome);
}

Route<void> _slideRouteFor(WidgetBuilder builder) {
  if (AppPlatform.isCupertino) {
    return CupertinoPageRoute<void>(builder: builder);
  }
  // A phone that is not Apple, since Apple has already returned above — which
  // is Android. Asked through [AppTouch] rather than with a `Platform.isAndroid`
  // of its own so that the desktop's exemption from this pass is stated in one
  // file rather than restated in every one.
  if (AppTouch.isPhone) {
    return MaterialPageRoute<void>(builder: builder);
  }
  return _fadeSlideRoute(builder);
}

/// The desktop's arrival: a short fade with a three-percent slide under it.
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
///
/// A Mac takes the desktop's present instead — see [_sheetRouteFor].
Route<T> _sheetRoute<T>(
  WidgetBuilder builder, {
  ChromePresentationKind chrome = ChromePresentationKind.sheet,
}) {
  return ChromePolicy.tag(_sheetRouteFor<T>(builder), chrome);
}

Route<T> _sheetRouteFor<T>(WidgetBuilder builder) {
  // The one place in this file where "Apple" and "iPhone" come apart, and it
  // is worth being precise about why. `CupertinoSheetRoute` is not a
  // transition with an Apple curve on it — it is the iOS 13 card presentation:
  // the page underneath shrinks and rounds off behind a sheet that covers
  // everything but a strip at the top, and the way out is to drag it down.
  // That is a phone-shaped screen and a thumb, and a Mac has neither. A Mac
  // presents a modal moment by covering its window, which is precisely what
  // [_slideUpRoute] below already does for Windows and Linux — so macOS is
  // sent to the presentation the rest of the desktop ships rather than to
  // anything invented for it.
  //
  // [AppPlatform.isMacDevice] rather than turning [AppPlatform.isCupertino]
  // off, because everything *inside* the presented screen is still correct
  // here: the Cupertino controls, the Apple icons, Liquid Glass. Only the way
  // the screen arrives is wrong. And a `MUSICSYNC_UI=cupertino` preview on a
  // Windows desk must still show the iPhone card, since that is the thing it
  // is there to preview.
  //
  // [SheetScrollController] goes with the card, and nothing minds: all three
  // readers ask through `maybeOf` and already get null on every other desktop.
  if (AppPlatform.isMacDevice) return _slideUpRoute<T>(builder);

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
    // Opaque, so the shell underneath stops being painted once the player has
    // arrived. It used to be false, which kept a whole tab — its list, its
    // artwork, its mini player — rendering behind a screen that covers every
    // pixel of it, for as long as the player was open. Nothing is lost by the
    // change: both routes are drawn throughout the transition either way, and
    // what this page settles into is a `Scaffold` with a ground colour on it.
    opaque: true,
    pageBuilder: (context, animation, _) => builder(context),
    transitionsBuilder: (context, animation, _, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: AppMotion.entrance,
        // Leaving is its own curve, which is the whole of what
        // [AppMotion.exit] exists for and this was the one motion in the
        // product not using it. Decelerating on the way out — which is what a
        // single `curve:` gives you, run backwards — holds the screen almost
        // still for the first third of the dismissal and then drops it, so a
        // flick down reads as a hesitation before it reads as a dismissal.
        // Accelerating out leaves immediately and is off screen sooner at the
        // same duration.
        reverseCurve: AppMotion.exit,
      );

      // The card the finger just left, painted over the incoming screen and
      // faded away across the same curve the slide uses. The artwork already
      // flies as a `Hero`; this is what makes the *colour* travel too, so the
      // page reads as growing out of the card rather than as a new screen
      // that happens to slide up in front of it. Read once, here, rather than
      // watched — the colour this fades *from* is the mini player's, at the
      // moment the player opened, and has no reason to track a theme change
      // mid-transition.
      //
      // Cupertino's `CupertinoSheetRoute` doesn't expose a `transitionsBuilder`
      // the same way, so this is a Material/Android-only enhancement for now
      // — the iOS sheet keeps its plain slide-up, colour included.
      final startColor = context.music.accentField;

      return SlideTransition(
        position: Tween(
          begin: const Offset(0, 1),
          end: Offset.zero,
        ).animate(curved),
        child: Stack(
          children: [
            child,
            IgnorePointer(
              child: FadeTransition(
                opacity: Tween(begin: 1.0, end: 0.0).animate(curved),
                child: ColoredBox(color: startColor),
              ),
            ),
          ],
        ),
      );
    },
  );
}
