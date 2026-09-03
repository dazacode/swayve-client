import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/design/design.dart';

/// The only celebration in the product, and the three ways it could go wrong.
///
/// A burst that never leaves is litter over every screen for the rest of the
/// session; a burst that swallows taps is worse than no burst at all; and a
/// burst that fires when somebody has asked the platform for less animation is
/// a decoration overruling an accessibility setting. None of the three would
/// fail anything else in this suite — the app would look fine in a screenshot.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Widget host({required bool reduceMotion, required VoidCallback onTap}) {
    return MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduceMotion),
        child: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: GestureDetector(
                onTap: () {
                  onTap();
                  showConfettiBurst(context);
                },
                child: const SizedBox(
                  width: 200,
                  height: 200,
                  child: Text('tap me'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('it arrives, and it leaves', (tester) async {
    await tester.pumpWidget(host(reduceMotion: false, onTap: () {}));

    await tester.tap(find.text('tap me'));
    await tester.pump();
    expect(find.byType(ConfettiBurst), findsOneWidget);

    // Past the end of the fall, plus room for the overlay entry to be taken
    // out. `pumpAndSettle` is deliberately not used: an animation that never
    // ended would hang the test rather than fail it.
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.byType(ConfettiBurst), findsNothing);
  });

  testWidgets('it does not eat the taps underneath it', (tester) async {
    var taps = 0;
    await tester.pumpWidget(host(reduceMotion: false, onTap: () => taps++));

    await tester.tap(find.text('tap me'));
    await tester.pump();
    expect(find.byType(ConfettiBurst), findsOneWidget);

    // Mid-fall, with paper over the whole screen: the button below still
    // works, which is what IgnorePointer is there for.
    await tester.pump(const Duration(milliseconds: 800));
    await tester.tap(find.text('tap me'));
    await tester.pump();
    expect(taps, 2);

    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
  });

  testWidgets('reduce motion means no burst at all', (tester) async {
    await tester.pumpWidget(host(reduceMotion: true, onTap: () {}));

    await tester.tap(find.text('tap me'));
    await tester.pump();

    expect(find.byType(ConfettiBurst), findsNothing);
  });
}
