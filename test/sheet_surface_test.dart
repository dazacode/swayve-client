import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/features/player/queue_sheet.dart';

/// A sheet body presented through `showCupertinoModalPopup` has no [Material]
/// above it, and the framework's answer to unstyled text is loud: white-on-red
/// with a yellow double underline.
///
/// ## Why this is worth a test of its own
///
/// It shipped. The queue sheet went out with every string underlined, and no
/// gate caught it — not `flutter analyze`, not the widget suite, not the
/// simulator launch test. The reason is worth writing down, because it is the
/// reason this test is shaped the way it is: `AppPlatform.conventions` resolves
/// from a compile-time `String.fromEnvironment`, so a test run on Windows or
/// Linux reports `fluent` and a `showQueueSheet` call there always takes the
/// **Material** branch. The broken path is not merely untested on the machine
/// the suite runs on; it is unreachable from it.
///
/// So the assertion cannot go through the presenter. It goes through the
/// surface widget the presenter uses, which can be pumped anywhere.
///
/// The check is on `decoration` specifically rather than on the whole resolved
/// style. That is the field the bug actually turns on: the product's own
/// [AppType] styles merge over the fallback and set colour, size, weight and
/// spacing, so every other field looks correct and only `decoration` survives
/// from the fallback to give the game away.
void main() {
  /// The fallback `WidgetsApp` installs when nothing else has claimed the text
  /// — see `TextStyle`'s "consider putting your text in a Material" debug
  /// label. Named here so a failure reads as what it is.
  const fallbackDecoration = TextDecoration.underline;

  /// A route with no [Material] in it, which is what `showCupertinoModalPopup`
  /// hands its builder.
  ///
  /// A real [MaterialApp] with a bare `home`, rather than a hand-built
  /// `WidgetsApp`: the fallback style lives on the widget that wraps the
  /// [Navigator], so a `WidgetsApp` given only a `builder` — no `home`, no
  /// `onGenerateRoute`, and therefore no navigator — sits *outside* it and
  /// inherits nothing. That construction quietly proves the opposite of what it
  /// looks like it proves. `MaterialApp` supplies a theme and a navigator but
  /// no [Material]; only [Scaffold] and friends do that, which is exactly the
  /// position a sheet body is in.
  Widget bareRoute(Widget child) =>
      MaterialApp(theme: AppTheme.dark(), home: child);

  testWidgets('a bare Cupertino route really does underline its text', (
    tester,
  ) async {
    // The control. Without this the test below could pass because the fallback
    // had changed or was never applied, rather than because the surface fixed
    // anything — a green test proving nothing, which is the failure mode this
    // whole file exists to catch in the app.
    await tester.pumpWidget(
      bareRoute(
        Builder(
          builder: (context) {
            expect(
              DefaultTextStyle.of(context).style.decoration,
              fallbackDecoration,
              reason:
                  'If this ever stops being true, the assertion below has '
                  'stopped testing anything and this file needs rewriting.',
            );
            return const SizedBox.shrink();
          },
        ),
      ),
    );
  });

  testWidgets('a queue sheet surface gives its text a style to inherit', (
    tester,
  ) async {
    late TextDecoration? decoration;

    await tester.pumpWidget(
      bareRoute(
        QueueSheetSurface(
          ground: AppTheme.dark().extension<MusicTheme>()!.surface,
          child: Builder(
            builder: (context) {
              decoration = DefaultTextStyle.of(context).style.decoration;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    expect(
      decoration,
      isNot(fallbackDecoration),
      reason:
          'Text under a sheet surface must not inherit the framework\'s '
          '"no Material above me" fallback. A yellow double underline on every '
          'string in the queue is what this looks like on a device.',
    );
  });
}
