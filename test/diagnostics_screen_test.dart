import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/diagnostics/crash_reporter.dart';
import 'package:music_sync/core/diagnostics/log.dart';
import 'package:music_sync/core/diagnostics/log_event.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/plugins/plugin_manager.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/app_role.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/player_controller.dart';
import 'package:music_sync/core/services/sound_controller.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/desktop/desktop_controller.dart';
import 'package:music_sync/features/settings/diagnostics_screen.dart';
import 'package:music_sync/features/settings/log_viewer_screen.dart';
import 'package:music_sync/mobile/mobile_controller.dart';
import 'package:provider/provider.dart';

/// The Diagnostics screen, and the log reader it opens.
///
/// These are the things only the interface can get wrong: a section that does
/// not appear, a value that never reaches the row, a privacy promise that is
/// made in the export but not on the screen, an export button that copies
/// nothing, and a log viewer that draws every event it holds rather than the
/// ones the filter asked for.
void main() {
  late Directory root;
  late AppPaths paths;
  late AppDatabase db;
  late LibraryStore library;
  late PlayerController player;
  late SoundController sound;
  late PluginManager plugins;

  Track song(String id) => Track(
        id: id,
        hash: 'h$id',
        title: 'Squabble Up',
        artist: 'Kendrick Lamar',
        albumArtist: 'Kendrick Lamar',
        album: 'GNX',
        duration: const Duration(minutes: 3),
        format: 'flac',
        fileSize: 4096,
        sourcePath: '/music/$id.flac',
        dateAdded: DateTime(2026),
        lastModified: DateTime(2026),
      );

  setUp(() async {
    // Nothing here writes a log file: with no directory attached, [Log] stays
    // in memory and `CrashReporter` reads an empty crash log, which is exactly
    // the state a fresh install is in.
    Log.resetForTest();

    root = Directory.systemTemp.createTempSync('swayve_diagnostics_');
    paths = await AppPaths.forRoot(root, makeCurrent: false);
    db = AppDatabase.openInMemory();
    library = LibraryStore(db)..reload();
    player = PlayerController(library: library, database: db);
    sound = SoundController(database: db);
    plugins = PluginManager(database: db, paths: paths);
  });

  tearDown(() {
    plugins.dispose();
    sound.dispose();
    player.dispose();
    db.dispose();
    Log.resetForTest();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  /// The chrome both hosts sit in, and the reason it is shared.
  ///
  /// The Diagnostics screen carries a switch — verbose logging — and a switch
  /// in this product is [AdaptiveSwitchRow], which on Windows is WinUI's
  /// `ToggleSwitch` and asserts if it cannot find a [fluent.FluentTheme] above
  /// it. These tests run on whichever machine somebody is sitting at, so a host
  /// that supplied only a `MaterialApp` passed on a Mac and threw on the
  /// developer machine this app's desktop half is actually built on.
  ///
  /// `app.dart` puts the Fluent theme in `MaterialApp.builder`, above the
  /// navigator, and this mirrors that rather than inventing a second
  /// arrangement — a test host that differs from the real tree is a test that
  /// can pass while the app is broken.
  Widget appAround(Widget child) => MaterialApp(
        theme: AppTheme.dark(),
        localizationsDelegates: const [fluent.FluentLocalizations.delegate],
        builder: (context, inner) => fluent.FluentTheme(
          data: fluent.FluentThemeData(),
          child: inner!,
        ),
        home: child,
      );

  /// The app around the screen, as a phone runs it.
  Widget phone(MobileController mobile, Widget child) {
    return MultiProvider(
      providers: [
        Provider<AppRole>.value(value: AppRole.mobile),
        Provider<AppDatabase>.value(value: db),
        ChangeNotifierProvider<LibraryStore>.value(value: library),
        ChangeNotifierProvider<PlayerController>.value(value: player),
        ChangeNotifierProvider<SoundController>.value(value: sound),
        ChangeNotifierProvider<PluginManager>.value(value: plugins),
        ChangeNotifierProvider<MobileController>.value(value: mobile),
      ],
      child: MediaQuery(
        data: const MediaQueryData(size: Size(420, 900)),
        child: appAround(child),
      ),
    );
  }

  /// The same screen with the computer's providers, which is a different tree:
  /// there is no [MobileController] on a desktop and asking for one throws.
  Widget computer(DesktopController desktop, Widget child) {
    return MultiProvider(
      providers: [
        Provider<AppRole>.value(value: AppRole.desktop),
        Provider<AppDatabase>.value(value: db),
        ChangeNotifierProvider<LibraryStore>.value(value: library),
        ChangeNotifierProvider<PlayerController>.value(value: player),
        ChangeNotifierProvider<SoundController>.value(value: sound),
        ChangeNotifierProvider<PluginManager>.value(value: plugins),
        ChangeNotifierProvider<DesktopController>.value(value: desktop),
      ],
      child: MediaQuery(
        data: const MediaQueryData(size: Size(1200, 900)),
        child: appAround(child),
      ),
    );
  }


  MobileController newPhone() => MobileController(
        database: db,
        library: library,
        paths: paths,
        identity: const DeviceIdentity(id: 'phone', name: 'Test Phone'),
      );

  DesktopController newComputer() => DesktopController(
        database: db,
        library: library,
        identity: const DeviceIdentity(id: 'pc', name: 'Test PC'),
        paths: paths,
      );

  group('what the screen shows', () {
    testWidgets('every section is on the page, in order', (tester) async {
      final mobile = newPhone();
      addTearDown(mobile.dispose);

      await tester.pumpWidget(phone(mobile, const DiagnosticsScreen()));
      await tester.pumpAndSettle();

      for (final section in [
        'App',
        'Device',
        'Library',
        'Sources',
        'Playback',
        'Errors',
        'Crashes',
        'Recording',
        'Export',
      ]) {
        await tester.ensureVisible(find.text(section.toUpperCase()));
        await tester.pumpAndSettle();
        expect(find.text(section.toUpperCase()), findsOneWidget);
      }
    });

    testWidgets('the library counts are the library, not a placeholder',
        (tester) async {
      db.upsertTrack(song('t1'));
      db.upsertTrack(song('t2'));
      library.reload();

      final mobile = newPhone();
      addTearDown(mobile.dispose);

      await tester.pumpWidget(phone(mobile, const DiagnosticsScreen()));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Tracks'));
      await tester.pumpAndSettle();
      expect(find.text('2'), findsWidgets);
    });

    testWidgets('no source pretends to exist before one is set up',
        (tester) async {
      final mobile = newPhone();
      addTearDown(mobile.dispose);

      await tester.pumpWidget(phone(mobile, const DiagnosticsScreen()));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('SOURCES'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Nothing is registered yet'), findsOneWidget);
    });

    testWidgets('the privacy promise is beside the export button, not buried',
        (tester) async {
      final mobile = newPhone();
      addTearDown(mobile.dispose);

      await tester.pumpWidget(phone(mobile, const DiagnosticsScreen()));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Copy report'));
      await tester.pumpAndSettle();

      // Same screenful as the button that sends it somewhere.
      expect(
        find.textContaining('no account details and no passwords or tokens'),
        findsOneWidget,
      );
    });

    testWidgets('the computer renders it too, with no phone in the tree',
        (tester) async {
      final desktop = newComputer();
      addTearDown(desktop.dispose);

      await tester.pumpWidget(computer(desktop, const DiagnosticsScreen()));
      await tester.pumpAndSettle();

      expect(find.text('Diagnostics'), findsOneWidget);
      // A computer's sources are the things it serves from, not a pairing.
      await tester.ensureVisible(find.text('Music folder'));
      await tester.pumpAndSettle();
      expect(find.text('Music folder'), findsOneWidget);
      expect(find.text('Library server'), findsOneWidget);
    });
  });

  group('exporting', () {
    late String? copied;

    setUp(() {
      copied = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    testWidgets('Copy report puts the whole document on the clipboard',
        (tester) async {
      final mobile = newPhone();
      addTearDown(mobile.dispose);

      await tester.pumpWidget(phone(mobile, const DiagnosticsScreen()));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Copy report'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy report'));
      await tester.pumpAndSettle();

      expect(copied, isNotNull);
      expect(copied, startsWith('SWAYVE DIAGNOSTIC REPORT'));
      expect(copied, contains('PLAYBACK'));
      expect(copied, contains('RECENT LOG'));
    });

    testWidgets('Read it first shows the same document on screen',
        (tester) async {
      final mobile = newPhone();
      addTearDown(mobile.dispose);

      await tester.pumpWidget(phone(mobile, const DiagnosticsScreen()));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Read it first'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Read it first'));
      await tester.pumpAndSettle();

      // At least one, not exactly one, and the difference is a platform and
      // not a looseness. [AppPage] uses a collapsing large title on Apple
      // platforms, which renders the title *twice* — once at 32/900 in the
      // header and once at 16/600 in the bar it collapses into — so a count of
      // one here is an assertion that the test is running on Windows. It
      // passed locally and failed on the macOS runner for exactly that reason.
      //
      // The count was never what this test is about. That the document itself
      // is on screen is the next line, and that one stays exact.
      expect(find.text('Diagnostic report'), findsAtLeastNWidgets(1));
      expect(
        find.textContaining('SWAYVE DIAGNOSTIC REPORT'),
        findsOneWidget,
      );
    });
  });

  group('the log viewer', () {
    testWidgets('opens from the Errors section and shows what was logged',
        (tester) async {
      Log.warn(LogSubsystem.plugin, 'Source timed out');
      Log.error(LogSubsystem.playback, 'Stream would not open');

      final mobile = newPhone();
      addTearDown(mobile.dispose);

      await tester.pumpWidget(phone(mobile, const DiagnosticsScreen()));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('View error log'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('View error log'));
      await tester.pumpAndSettle();

      expect(find.byType(LogViewerScreen), findsOneWidget);
      expect(find.textContaining('Source timed out'), findsOneWidget);
      expect(find.textContaining('Stream would not open'), findsOneWidget);
    });

    testWidgets('the level filter narrows what is drawn', (tester) async {
      Log.info(LogSubsystem.app, 'Started up');
      Log.warn(LogSubsystem.plugin, 'Source timed out');
      Log.error(LogSubsystem.playback, 'Stream would not open');

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(size: Size(420, 900)),
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const LogViewerScreen.errors(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Started up'), findsOneWidget);

      await tester.tap(find.text('Errors'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Started up'), findsNothing);
      expect(find.textContaining('Source timed out'), findsNothing);
      expect(find.textContaining('Stream would not open'), findsOneWidget);
    });

    testWidgets('a long log is built lazily rather than all at once',
        (tester) async {
      // The ring holds a thousand events. A column of a thousand `Text`
      // widgets is the thing this screen must never become — the person
      // scrolling it is usually already looking at a performance problem.
      for (var i = 0; i < 1000; i++) {
        Log.info(LogSubsystem.app, 'Event number $i');
      }

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(size: Size(420, 900)),
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const LogViewerScreen.errors(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('1000 lines'), findsOneWidget);
      expect(
        find.byType(SelectableText, skipOffstage: false).evaluate().length,
        lessThan(100),
      );
    });

    testWidgets('the crash log says nothing has crashed, and means it',
        (tester) async {
      // Reset inside the test body rather than in `setUp` or `tearDown`.
      // `CrashReporter` serialises its writes behind a future, and a future
      // made outside a widget test's fake clock is one that clock never
      // completes — so a reporter reset between tests would leave every later
      // read waiting forever. Made here, it settles on the first pump.
      CrashReporter.resetForTest();

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(size: Size(420, 900)),
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const LogViewerScreen.crashes(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('NO CRASHES'), findsOneWidget);
      // No level filter: crash-file lines carry no level this screen can read.
      expect(find.text('Warnings'), findsNothing);
    });
  });
}
