import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/widgets/adaptive.dart' show AppIcons;
import 'package:music_sync/core/widgets/app_button.dart';
import 'package:music_sync/design/design.dart';

/// Whether the buttons can be reached without a mouse.
///
/// Every button in this product could be clicked and none of them could be
/// tabbed to, which went unnoticed for as long as it did because the two
/// platforms the app grew up on hide it: a phone has no focus at all, and on
/// Windows nobody reached for Tab. macOS is where it stops being possible to
/// miss — Full Keyboard Access is a system setting there, and with it on the
/// OS tabs between every control and rings the one it lands on.
///
/// These are the four things that have to be true for that to work, and each
/// of them fails silently: a button that cannot take focus is not an error,
/// it is a button the keyboard walks straight past.
void main() {
  Widget host(Widget child, {ThemeData? theme}) => MaterialApp(
    theme: theme ?? AppTheme.dark(),
    home: Scaffold(body: Center(child: child)),
  );

  /// Moves the keyboard focus one step, the way the Tab key does.
  Future<void> tab(WidgetTester tester) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
  }

  /// Whether the keyboard is currently on something inside `finder`.
  ///
  /// Asked this way rather than through `Focus.of(..., scopeOk: true)`, which
  /// looks like it answers the question and does not: with no focusable widget
  /// in between it climbs to the enclosing [FocusScope], and a scope reports
  /// `hasFocus` whether or not anything in it was reachable. That reads as a
  /// pass for a control the keyboard walked straight past.
  bool keyboardIsIn(WidgetTester tester, Finder finder) {
    final context = tester.binding.focusManager.primaryFocus?.context;
    if (context == null) return false;
    return find
        .ancestor(of: find.byWidget(context.widget), matching: finder)
        .evaluate()
        .isNotEmpty;
  }

  group('AppButton', () {
    testWidgets('Tab reaches it', (tester) async {
      await tester.pumpWidget(host(AppButton(label: 'Next', onPressed: () {})));
      await tab(tester);

      expect(
        keyboardIsIn(tester, find.byType(AppButton)),
        isTrue,
        reason: 'Tab should land on the only control on the screen',
      );
    });

    testWidgets('Return presses it', (tester) async {
      var pressed = 0;
      await tester.pumpWidget(
        host(AppButton(label: 'Next', onPressed: () => pressed++)),
      );
      await tab(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(pressed, 1);
    });

    testWidgets('Space presses it', (tester) async {
      var pressed = 0;
      await tester.pumpWidget(
        host(AppButton(label: 'Next', onPressed: () => pressed++)),
      );
      await tab(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();

      expect(pressed, 1, reason: 'Space is what a focused button expects');
    });

    testWidgets('a disabled button is not somewhere the keyboard stops', (
      tester,
    ) async {
      await tester.pumpWidget(host(const AppButton(label: 'Next')));
      final before = tester.binding.focusManager.primaryFocus;

      await tab(tester);

      expect(
        keyboardIsIn(tester, find.byType(AppButton)),
        isFalse,
        reason: 'a button with no callback is not a place to stop',
      );
      expect(
        tester.binding.focusManager.primaryFocus,
        same(before),
        reason: 'and Tab found nothing else to move to either',
      );
    });

    testWidgets('focus does not move anything on the screen', (tester) async {
      await tester.pumpWidget(host(AppButton(label: 'Next', onPressed: () {})));
      final resting = tester.getSize(find.byType(AppButton));

      await tab(tester);

      expect(
        tester.getSize(find.byType(AppButton)),
        resting,
        reason: 'the ring is drawn outside the box, so nothing reflows',
      );
    });
  });

  group('AppIconButton', () {
    testWidgets('Tab reaches it and Return presses it', (tester) async {
      var pressed = 0;
      await tester.pumpWidget(
        host(
          AppIconButton(
            icon: AppIcons.back,
            onPressed: () => pressed++,
            tooltip: 'Back',
          ),
        ),
      );
      await tab(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(pressed, 1, reason: 'the transport is reachable too');
    });
  });
}
