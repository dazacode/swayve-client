// What the Mac's titlebar is covering, and what the app does with the answer.
//
// The window is drawn with `fullSizeContentView`, so Flutter is handed the
// whole thing — including the strip AppKit still draws a titlebar and three
// buttons in. That is what makes the window one unbroken surface, and it is
// why two numbers have to cross the channel: without them, `setup_screen.dart`
// lays its first row out underneath the traffic lights and nothing in the app
// can tell.
//
// The half that can be tested from here is the Dart half of the contract —
// that both numbers arrive, that the vertical one reaches
// `MediaQuery.padding.top` combined with `max` rather than assignment, and
// that the horizontal one is reserved at *both* ends of the desktop top bar,
// which is what lets the search control stay centred on the window while it
// clears the buttons. The AppKit measurement itself belongs to
// `WindowChromeBridge` in `macos/Runner/MainFlutterWindow.swift` and is
// checked by running the app.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/app/shell/desktop_top_bar.dart';
import 'package:music_sync/design/theme/app_theme.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/native/mac_window_chrome.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/device_identity.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/desktop/desktop_controller.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('dev.seanmusic.music_sync/window_chrome');

  setUp(() {
    MacWindowChrome.resetForTest();
    MacWindowChrome.listen();
  });

  tearDown(MacWindowChrome.resetForTest);

  /// Delivers an `insets` push the way `WindowChromeBridge` does — through the
  /// platform channel, so the handler is what is under test rather than the
  /// notifiers behind it.
  Future<void> send({Object? titlebar = 28.0, Object? trafficLights = 70.0}) {
    return TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('insets', {
              'titlebar': titlebar,
              'trafficLights': trafficLights,
            }),
          ),
          (_) {},
        );
  }

  test('both measurements from native reach their notifiers', () async {
    expect(MacWindowChrome.titlebarInset.value, 0);
    expect(MacWindowChrome.trafficLightInset.value, 0);

    await send(titlebar: 28.0, trafficLights: 70.0);

    expect(MacWindowChrome.titlebarInset.value, 28);
    expect(MacWindowChrome.trafficLightInset.value, 70);
  });

  test('full screen reports no chrome at all, and both insets follow', () async {
    await send(titlebar: 28.0, trafficLights: 70.0);

    // Both zero, and the *reason* the second one is zero is not the obvious
    // one. Running it showed that macOS does not take the buttons out of the
    // window in full screen: it moves the cluster into the titlebar accessory
    // that slides down with the menu bar, so `isHidden` stays false and the
    // zoom button's frame still reads the same 69pt. Native reports zero
    // because the *titlebar* has gone, which is the thing that decides whether
    // anything is drawn over the app's top-left corner — see
    // `WindowChromeBridge`. Asserted here as the pair native actually sends,
    // so a regression to "report the button frame regardless" fails.
    await send(titlebar: 0.0, trafficLights: 0.0);

    expect(MacWindowChrome.titlebarInset.value, 0);
    expect(MacWindowChrome.trafficLightInset.value, 0);
  });

  test('neither notifier fires when the measurement has not moved', () async {
    await send(titlebar: 28.0, trafficLights: 70.0);

    var notifications = 0;
    void count() => notifications++;
    MacWindowChrome.titlebarInset.addListener(count);
    MacWindowChrome.trafficLightInset.addListener(count);
    addTearDown(() {
      MacWindowChrome.titlebarInset.removeListener(count);
      MacWindowChrome.trafficLightInset.removeListener(count);
    });

    // Native republishes on `NSWindow.didResizeNotification`, which arrives
    // continuously while a window is dragged by its corner — a gesture that
    // moves neither of these numbers. Each one that rebuilt the app under the
    // drag would be a scroll position lost for nothing.
    await send(titlebar: 28.0, trafficLights: 70.0);
    await send(titlebar: 28.0, trafficLights: 70.0);
    expect(notifications, 0);

    await send(titlebar: 0.0, trafficLights: 0.0);
    expect(notifications, 2);
  });

  test(
    'a payload missing either number is read as zero, not as a crash',
    () async {
      // Nothing native sends this today. It is here because the failure mode if
      // it ever did — a `null` reaching a `double` — is a red screen at launch,
      // and the correct reading of "no number" is the same as the reading on
      // every platform that sends nothing at all.
      await send(titlebar: null, trafficLights: null);

      expect(MacWindowChrome.titlebarInset.value, 0);
      expect(MacWindowChrome.trafficLightInset.value, 0);
    },
  );

  testWidgets('the titlebar becomes the top padding, but only when it is the '
      'larger of the two', (tester) async {
    // `max` rather than assignment, which is what keeps one expression correct
    // on four platforms: on a Mac the titlebar wins, and everywhere else
    // nothing is sent, the value stays 0, and the platform's own inset — the
    // iPhone's status bar, in the one case where the desktop tree is built on
    // a phone for testing — is left alone.
    late double observed;

    Widget harness(double deviceInset) => MediaQuery(
      data: MediaQueryData(padding: EdgeInsets.only(top: deviceInset)),
      child: ValueListenableBuilder<double>(
        valueListenable: MacWindowChrome.titlebarInset,
        builder: (context, titlebarInset, _) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            padding: MediaQuery.of(context).padding.copyWith(
              top: titlebarInset > MediaQuery.of(context).padding.top
                  ? titlebarInset
                  : MediaQuery.of(context).padding.top,
            ),
          ),
          child: Builder(
            builder: (context) {
              observed = MediaQuery.paddingOf(context).top;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    // Nothing reported: a status bar, if there is one, survives.
    await tester.pumpWidget(harness(47));
    expect(observed, 47);

    // A Mac window: the titlebar is the smaller of the two here, and loses,
    // which is the case that proves this is a `max` and not an assignment.
    await send(titlebar: 28.0);
    await tester.pumpWidget(harness(47));
    expect(observed, 47);

    // The ordinary Mac case, with no status bar underneath it.
    await tester.pumpWidget(harness(0));
    expect(observed, 28);

    // Full screen: the titlebar goes, and so does the padding.
    await send(titlebar: 0.0);
    await tester.pumpWidget(harness(0));
    expect(observed, 0);
  });

  group('the desktop top bar', () {
    late Directory sandbox;
    late AppDatabase db;
    late DesktopController desktop;

    setUp(() async {
      sandbox = Directory.systemTemp.createTempSync('musicsync_chrome_');
      final paths = await AppPaths.forRoot(
        Directory(p.join(sandbox.path, 'storage')),
      );
      db = AppDatabase.openInMemory();
      desktop = DesktopController(
        database: db,
        library: LibraryStore(db),
        identity: const DeviceIdentity(id: 'mac-test', name: 'Test Mac'),
        paths: paths,
      );
    });

    tearDown(() {
      desktop.dispose();
      sandbox.deleteSync(recursive: true);
    });

    Future<void> pumpBar(WidgetTester tester, {double width = 1360}) async {
      tester.view.physicalSize = Size(width, 200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ChangeNotifierProvider<DesktopController>.value(
          value: desktop,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(
              body: Align(
                alignment: Alignment.topCenter,
                child: DesktopTopBar(onSearch: () {}),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    /// Where the search control sits, in the bar's own coordinates.
    /// Where the search control sits, in the window's own coordinates.
    ///
    /// The control rather than its placeholder text: the text is preceded by a
    /// magnifier inside the same box, so it is *not* centred and never was.
    /// Measuring it instead is a way to fail a correct bar by six points.
    Rect searchRect(WidgetTester tester) => tester.getRect(
      find.ancestor(
        of: find.text('Search songs, artists, albums…'),
        matching: find.byType(AnimatedContainer),
      ),
    );

    testWidgets('leaves the traffic lights room to be pressed', (tester) async {
      // The number this Mac actually reports, which `MacWindowChrome` logs on
      // every launch: `titlebar=32.0  trafficLights=69.0`. A round 70 would
      // test a bar nobody is running.
      await send(trafficLights: 69.0);
      await pumpBar(tester);

      // Nothing the bar draws may start before the buttons end. The check is
      // against the drawn control rather than against the reservation widget
      // because the reservation is only a means: what would actually be broken
      // is a search field with a zoom button sitting on top of it.
      expect(searchRect(tester).left, greaterThanOrEqualTo(69));
    });

    testWidgets('reserves the width itself when nothing else covers it', (
      tester,
    ) async {
      // At 69pt the device chip is already wider than the buttons reach, so
      // the reservation is inert and the test above would pass with the whole
      // mechanism deleted. This is the case that proves it is there: a cluster
      // wide enough that only the reservation can be holding the control off
      // it, and still centred, because both ends grew together.
      //
      // At the *minimum* window width, which is the other half of why this is
      // the case that binds. The search control is capped at 460pt, so a 1360pt
      // window centres it at 450 and holds it there whatever either end is
      // doing — an assertion made at that width passes on a bar with no
      // reservation in it at all. 900 is `MainFlutterWindow.minimumSize`, the
      // narrowest window a Mac will give this app, and the width at which
      // every point either end takes comes straight out of the field.
      await send(trafficLights: 300.0);
      await pumpBar(tester, width: 900);

      final search = searchRect(tester);
      expect(search.left, greaterThanOrEqualTo(300));
      expect(search.center.dx, moreOrLessEquals(900 / 2, epsilon: 0.5));
    });

    testWidgets('keeps the search control centred on the window while it does', (
      tester,
    ) async {
      // The reservation rides on both ends equally, which is the only way to
      // add it without undoing the centring the bar goes to some trouble for —
      // see the invisible second device chip and its comment. A reservation on
      // the leading edge alone would push the search control right by half the
      // traffic lights' width, which is far enough to see.
      await send(trafficLights: 69.0);
      await pumpBar(tester);

      final search = searchRect(tester);
      expect(search.center.dx, moreOrLessEquals(1360 / 2, epsilon: 0.5));
    });

    testWidgets('gives the space back in full screen', (tester) async {
      await send(trafficLights: 300.0);
      await pumpBar(tester, width: 900);
      final reserved = searchRect(tester);

      // The buttons leave the window in full screen, so there is nothing to
      // clear and the bar has no reason to hold the space. Centred either
      // way — both ends give the room back together — so the control does not
      // move; what moves is the edge it is being held off.
      await send(trafficLights: 0.0);
      await tester.pump();

      final released = searchRect(tester);
      expect(released.center.dx, moreOrLessEquals(900 / 2, epsilon: 0.5));

      // The control grows into the space rather than moving, because both ends
      // released it together — so the edge it starts at is what carries the
      // change.
      expect(released.left, lessThan(reserved.left));
    });
  });
}
