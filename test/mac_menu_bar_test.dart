import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/app/shell/desktop_shell.dart';
import 'package:music_sync/app/shell/mac_menu_bar.dart';
import 'package:music_sync/app/shell/nav_destination.dart';
import 'package:music_sync/app/theme/platform.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/services/app_role.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/player_controller.dart';
import 'package:provider/provider.dart';

/// The Mac's menu bar, and in particular the one thing about it that can go
/// quietly wrong.
///
/// A menu bar is a set of *printed claims* about the keyboard: ⌘5 beside
/// Artists is a promise, in writing, that pressing ⌘5 goes to Artists. Nothing
/// enforces that promise at runtime — AppKit will happily draw ⌘5 beside an
/// item wired to Libraries, and the person reading it has no way to tell
/// except by pressing it. So the interesting failure here is not "the menu is
/// missing" but "the menu and `DesktopShell._shortcuts` have drifted apart",
/// and every test below is aimed at that.
///
/// The structural half runs against [buildMacMenus] rather than against a
/// pumped widget, deliberately. The questions being asked — which items exist,
/// what they are called, which activator each carries, which intent each
/// raises — are answered by the returned tree and by nothing else, and a test
/// that had to stand up a player and a window first would be answering them
/// through two layers that are not what is under test. The widget half is one
/// test, about the gate, because that *is* about the tree.
void main() {
  // ------------------------------------------------------------------ helpers

  List<PlatformMenuItem> menus({
    bool hasTrack = true,
    bool hasNext = true,
    bool isPlaying = false,
    bool shuffle = false,
    PlayerRepeat repeat = PlayerRepeat.off,
    VoidCallback? onAddMusic = _noop,
  }) {
    return buildMacMenus(
      transport: (
        hasTrack: hasTrack,
        hasNext: hasNext,
        isPlaying: isPlaying,
        shuffle: shuffle,
        repeat: repeat,
      ),
      onPlayPause: _noop,
      onPrevious: _noop,
      onNext: _noop,
      onToggleShuffle: _noop,
      onCycleRepeat: _noop,
      onAddMusic: onAddMusic,
      onHelp: _noop,
    );
  }

  PlatformMenu menuNamed(String label, {List<PlatformMenuItem>? within}) {
    final top = within ?? menus();
    return top.firstWhere((item) => item.label == label) as PlatformMenu;
  }

  /// A menu's items with its groups flattened away.
  ///
  /// [PlatformMenuItemGroup] is how a separator is spelled — it is a container
  /// rather than an item, and its members are what AppKit actually draws. Every
  /// test below wants the drawn items, not the grouping.
  List<PlatformMenuItem> itemsOf(PlatformMenu menu) => <PlatformMenuItem>[
    for (final item in menu.menus)
      if (item is PlatformMenuItemGroup) ...item.members else item,
  ];

  PlatformMenuItem itemNamed(PlatformMenu menu, String label) =>
      itemsOf(menu).firstWhere((item) => item.label == label);

  /// Compares an activator against the one the shell would bind for [key].
  ///
  /// Field by field rather than by `==`, because [SingleActivator] does
  /// implement equality but a failure on the whole object prints two opaque
  /// blobs; naming the modifier that differs is the entire diagnostic.
  void expectChord(MenuSerializableShortcut? shortcut, LogicalKeyboardKey key) {
    final expected = shellChord(key);
    expect(shortcut, isA<SingleActivator>(), reason: '$key');
    final actual = shortcut! as SingleActivator;
    expect(actual.trigger, expected.trigger, reason: '$key trigger');
    expect(actual.meta, expected.meta, reason: '$key meta');
    expect(actual.control, expected.control, reason: '$key control');
    expect(actual.shift, expected.shift, reason: '$key shift');
    expect(actual.alt, expected.alt, reason: '$key alt');
  }

  // ------------------------------------------------------------- the top level

  group('the menus a Mac application is expected to have', () {
    test('are the six of them, in the order AppKit draws them', () {
      expect(menus().map((menu) => menu.label).toList(), <String>[
        'Swayve',
        'File',
        'Playback',
        'View',
        'Window',
        'Help',
      ]);
    });

    test('are all real submenus rather than bare items', () {
      // A top-level `PlatformMenuItem` that is not a `PlatformMenu` would draw
      // as a menu title that does nothing when clicked.
      for (final menu in menus()) {
        expect(menu, isA<PlatformMenu>(), reason: menu.label);
      }
    });
  });

  group('the application menu', () {
    /// Every system-provided item in the Swayve menu, by type.
    Set<PlatformProvidedMenuItemType> provided() =>
        <PlatformProvidedMenuItemType>{
          for (final item in itemsOf(menuNamed('Swayve')))
            if (item is PlatformProvidedMenuItem) item.type,
        };

    test("uses the system's About, Services, Hide and Quit", () {
      // The point of asserting this rather than trusting it: each of these is
      // one line to ask for and perhaps twenty to reimplement, and the
      // reimplementation would be an English string doing approximately the
      // right thing. `terminate:` is the item every other Mac application has,
      // in the language the machine is set to, carrying ⌘Q because AppKit put
      // it there rather than because this file did.
      expect(
        provided(),
        containsAll(<PlatformProvidedMenuItemType>[
          PlatformProvidedMenuItemType.about,
          PlatformProvidedMenuItemType.servicesSubmenu,
          PlatformProvidedMenuItemType.hide,
          PlatformProvidedMenuItemType.hideOtherApplications,
          PlatformProvidedMenuItemType.showAllApplications,
          PlatformProvidedMenuItemType.quit,
        ]),
      );
    });

    test('hand-rolls neither About nor Quit', () {
      // The regression this catches is somebody adding `PlatformMenuItem(label:
      // 'Quit Swayve', shortcut: ⌘Q)` beside the provided one, which draws two
      // Quits and gives one of them a key equivalent AppKit has already claimed.
      final labels = itemsOf(menuNamed('Swayve')).map((item) => item.label);
      expect(labels, isNot(contains(startsWith('Quit'))));
      expect(labels, isNot(contains(startsWith('About'))));
    });

    test('puts Settings where a Mac puts Settings, on the shell chord', () {
      final settings = itemNamed(menuNamed('Swayve'), 'Settings…');
      expectChord(settings.shortcut, LogicalKeyboardKey.comma);
      expect(settings.onSelectedIntent, isA<SelectDestinationIntent>());
      final intent = settings.onSelectedIntent! as SelectDestinationIntent;
      expect(intent.index, ShellDestination.settings.index);
    });
  });

  // -------------------------------------------------------------------- View

  group('the View menu', () {
    test('lists every destination the sidebar lists, in the same order', () {
      expect(
        itemsOf(menuNamed('View')).map((item) => item.label).toList(),
        desktopDestinations.map((destination) => destination.label).toList(),
      );
      expect(itemsOf(menuNamed('View')), hasLength(9));
    });

    test('prints the chord the shell actually binds, item for item', () {
      // The drift test, and the reason this file exists. `shellDigitKeys` and
      // `desktopDestinations` are the same two lists `DesktopShell._shortcuts`
      // is built from, so an insertion into `desktopGroups` moves the menu and
      // the keyboard together — this asserts they are still walked in step.
      final items = itemsOf(menuNamed('View'));
      for (var i = 0; i < items.length; i++) {
        expectChord(items[i].shortcut, shellDigitKeys[i]);
        expect(items[i].label, desktopDestinations[i].label);
      }
    });

    test(
      'raises the same intent the chord raises, pointing at the same page',
      () {
        final items = itemsOf(menuNamed('View'));
        for (var i = 0; i < items.length; i++) {
          expect(
            items[i].onSelectedIntent,
            isA<SelectDestinationIntent>(),
            reason: items[i].label,
          );
          final intent = items[i].onSelectedIntent! as SelectDestinationIntent;
          expect(intent.index, i, reason: items[i].label);
          // Nothing in the View menu may carry a callback of its own: a
          // callback is a second route into the shell, and a second route is
          // what drifts.
          expect(items[i].onSelected, isNull, reason: items[i].label);
        }
      },
    );

    test('holds its digits with the same modifier the search chord holds', () {
      // Eleven bindings, one decision — the rule `desktop_shell_shortcuts_test`
      // states for the chords, restated here for what the menu prints beside
      // them. A Mac where Search is ⌘K and Artists is Ctrl+5 would be a menu
      // bar telling the truth about one and lying about the other.
      final search = shellChord(LogicalKeyboardKey.keyK);
      for (final item in itemsOf(menuNamed('View'))) {
        final chord = item.shortcut! as SingleActivator;
        expect(chord.meta, search.meta, reason: item.label);
        expect(chord.control, search.control, reason: item.label);
      }
    });
  });

  // ---------------------------------------------------------------- Playback

  group('the Playback menu', () {
    test('names the action rather than the state, and flips with it', () {
      expect(itemsOf(menuNamed('Playback')).first.label, 'Play');
      final playing = menuNamed('Playback', within: menus(isPlaying: true));
      expect(itemsOf(playing).first.label, 'Pause');
    });

    test(
      'carries no shortcut on Play/Pause, so Space keeps typing a space',
      () {
        // Deliberate, not an omission. An NSMenu key equivalent is matched by
        // AppKit before the keystroke reaches Flutter at all, so binding Space
        // here would take it from the search field and the metadata editors —
        // the exact hazard `DesktopShell._shortcuts` is written to avoid, made
        // worse by being enforced a layer below the shortcut map.
        expect(itemNamed(menuNamed('Playback'), 'Play').shortcut, isNull);
      },
    );

    test('skips on ⌘← and ⌘→, spelled by the shell', () {
      final playback = menuNamed('Playback');
      expectChord(
        itemNamed(playback, 'Previous').shortcut,
        LogicalKeyboardKey.arrowLeft,
      );
      expectChord(
        itemNamed(playback, 'Next').shortcut,
        LogicalKeyboardKey.arrowRight,
      );
    });

    test('disables what the transport strip disables, and nothing else', () {
      final empty = menuNamed('Playback', within: menus(hasTrack: false));
      expect(itemNamed(empty, 'Play').onSelected, isNull);
      expect(itemNamed(empty, 'Previous').onSelected, isNull);

      final last = menuNamed('Playback', within: menus(hasNext: false));
      expect(itemNamed(last, 'Next').onSelected, isNull);
      // Shuffle and repeat stay live with an empty queue, exactly as the
      // buttons on the transport strip do — they are settings, not commands
      // against the current song.
      expect(itemsOf(last).last.onSelected, isNotNull);
    });

    test(
      'says what selecting the toggle will do, because there is no tick',
      () {
        // `PlatformMenuItem` has no `checked` field, so state cannot be drawn
        // beside the label and has to be carried by it. "Shuffle" next to no
        // marker is ambiguous; "Turn Shuffle Off" cannot be.
        expect(
          itemsOf(menuNamed('Playback')).map((item) => item.label),
          contains('Turn Shuffle On'),
        );
        expect(
          itemsOf(
            menuNamed('Playback', within: menus(shuffle: true)),
          ).map((item) => item.label),
          contains('Turn Shuffle Off'),
        );
      },
    );

    test('walks repeat in the order the transport button walks it', () {
      // The label names the *next* value, which is what `cycleRepeat` will move
      // to. If `PlayerRepeat.next` is ever reordered, this is what notices.
      String repeatLabel(PlayerRepeat repeat) => itemsOf(
        menuNamed('Playback', within: menus(repeat: repeat)),
      ).last.label;

      expect(repeatLabel(PlayerRepeat.off), 'Repeat Queue');
      expect(repeatLabel(PlayerRepeat.all), 'Repeat Song');
      expect(repeatLabel(PlayerRepeat.one), 'Turn Repeat Off');
      expect(PlayerRepeat.off.next, PlayerRepeat.all);
      expect(PlayerRepeat.all.next, PlayerRepeat.one);
      expect(PlayerRepeat.one.next, PlayerRepeat.off);
    });
  });

  // -------------------------------------------------------------------- File

  group('the File menu', () {
    test('opens search on ⌘K through the shell intent, not by index', () {
      // Through `OpenSearchIntent` rather than
      // `SelectDestinationIntent(search)`, because the two do different things:
      // one goes to Search and puts the caret in the field, the other leaves
      // somebody looking at a search page they still have to click into.
      final search = itemNamed(menuNamed('File'), 'Search');
      expectChord(search.shortcut, LogicalKeyboardKey.keyK);
      expect(search.onSelectedIntent, isA<OpenSearchIntent>());
    });

    test('greys out Add Music when there is no desktop controller', () {
      // The mobile-role Mac — `MUSICSYNC_ROLE=mobile`, which is how a
      // two-instance sync test is run on one machine. There is no music folder
      // to adopt in that configuration.
      expect(
        itemNamed(
          menuNamed('File', within: menus(onAddMusic: null)),
          'Add Music…',
        ).onSelected,
        isNull,
      );
      expect(itemNamed(menuNamed('File'), 'Add Music…').onSelected, isNotNull);
    });
  });

  // -------------------------------------------------------------------- gate

  group('the gate', () {
    test('is the real OS, not the styling', () {
      // `isCupertino` is the getter almost every other adaptive site asks, and
      // it is the wrong one here: it is true on an iPhone, and an iPhone has no
      // menu bar. It is also true on a Windows machine previewing the Apple
      // layout with `MUSICSYNC_UI=cupertino`, which has no menu bar either.
      expect(AppPlatform.isMacDevice, Platform.isMacOS);
      if (Platform.isIOS) {
        expect(AppPlatform.isCupertino, isTrue);
        expect(AppPlatform.isMacDevice, isFalse);
      }
    });

    testWidgets('builds a menu bar on a Mac and nothing anywhere else', (
      tester,
    ) async {
      // The channel has no implementation under `flutter_test`, and
      // `DefaultPlatformMenuDelegate` reports a failed send through
      // `FlutterError.reportError` — which is a test failure. Swallowing the
      // call is what lets the real delegate run.
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        SystemChannels.menu,
        (call) async => null,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.menu, null),
      );

      // `PlatformProvidedMenuItem` asserts against `defaultTargetPlatform`
      // rather than against `Platform`, and under `flutter_test` that is
      // Android whatever machine the suite is on.
      //
      // Cleared in a `finally` rather than an `addTearDown`, and that is not
      // fussiness: `TestWidgetsFlutterBinding` checks that no foundation debug
      // variable is still set at the end of the *test body*, which is before
      // any tear-down registered here would run. Left to a tear-down this
      // passes locally and fails as "a foundation debug variable was changed by
      // the test".
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;

      final database = AppDatabase.openInMemory();
      addTearDown(database.dispose);
      final library = LibraryStore(database);
      final player = PlayerController(library: library, database: database);
      addTearDown(player.dispose);

      const shell = SizedBox(key: ValueKey('shell'));
      try {
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              Provider<AppRole>.value(value: AppRole.desktop),
              ChangeNotifierProvider<LibraryStore>.value(value: library),
              ChangeNotifierProvider<PlayerController>.value(value: player),
              // Deliberately no `DesktopController`: the nullable read is the
              // path a build without one takes, and it must not throw.
            ],
            child: const MacMenuBar(child: shell),
          ),
        );

        expect(
          find.byType(PlatformMenuBar),
          AppPlatform.isMacDevice ? findsOneWidget : findsNothing,
        );
        // Whatever the platform, the widget is a pass-through: it draws nothing
        // and it must never swallow the window it was wrapped around.
        expect(find.byKey(const ValueKey('shell')), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });
}

/// A callback that records nothing.
///
/// The structural tests care whether an item is *enabled* — which
/// [PlatformMenuItem] spells as a non-null `onSelected` — rather than what
/// selecting it does. Top-level rather than a local, because a tear-off has to
/// be a compile-time constant to serve as a default argument above.
void _noop() {}
