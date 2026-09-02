import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/services/theme_controller.dart';
import 'package:music_sync/design/design.dart';

/// Guards on the wiring, not on the colour maths.
///
/// `accent_palette_test.dart` proves that a palette built from any seed is
/// legible and keeps the record's hue. That is worth nothing if the palette
/// never leaves the object: the accent has to travel seed -> [AppTheme.dark] ->
/// [MusicTheme] -> the widget that paints the circle, and every step in that
/// chain is one somebody can quietly break while every existing test stays
/// green. The failure mode is not an exception, it is an interface that has
/// stopped following the music and gone back to wearing Signal Blue.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// A seed no part of the chain could produce by accident.
  ///
  /// Deliberately far from Signal Blue on the wheel: a seed that normalised to
  /// something bluish would let a broken step pass by looking approximately
  /// right.
  const seed = Color(0xFFE5484D);
  final crimson = AccentPalette.from(seed);

  /// Pumps [child] under a theme wearing [accent] and hands back the context
  /// inside it, which is the only place the question "did the accent arrive?"
  /// can actually be asked.
  Future<BuildContext> pump(
    WidgetTester tester, {
    AccentPalette? accent,
    Widget child = const SizedBox(),
  }) async {
    late BuildContext captured;
    await tester.pumpWidget(
      MaterialApp(
        theme: accent == null ? AppTheme.dark() : AppTheme.dark(accent: accent),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              captured = context;
              return child;
            },
          ),
        ),
      ),
    );
    return captured;
  }

  group('the accent reaches the interface', () {
    testWidgets('a themed accent arrives through the extension and the scheme', (
      tester,
    ) async {
      final context = await pump(tester, accent: crimson);

      // The route almost everything takes.
      expect(context.music.accent, crimson.base);
      expect(context.music.accent, isNot(AppColors.accent));
      expect(context.music.onAccent, crimson.onAccent);
      expect(context.music.accentHover, crimson.hover);
      expect(context.music.accentPressed, crimson.pressed);

      // The other route, and the reason it is checked separately: several older
      // widgets — and every stock Material control the product hasn't restyled
      // — read the accent out of `colorScheme.primary` rather than out of the
      // extension. Filling one slot and forgetting the other produces a window
      // where the play button turns red and the text selection handles stay
      // blue, which reads as a bug rather than as a decision.
      final scheme = Theme.of(context).colorScheme;
      expect(scheme.primary, crimson.base);
      expect(scheme.onPrimary, crimson.onAccent);
    });

    testWidgets('nothing playing still wears Signal Blue', (tester) async {
      // The default argument is the brand, and it has to stay the brand. The
      // dynamic accent borrows the slot; a regression that made the no-argument
      // theme derive something would change how the app looks on launch, before
      // a record has been chosen.
      final context = await pump(tester);

      expect(context.music.accent, AppColors.accent);
      expect(context.music.onAccent, AppColors.textOnAccent);
      expect(Theme.of(context).colorScheme.primary, AppColors.accent);
    });

    testWidgets('the play button fills with the field, not the mark', (
      tester,
    ) async {
      // The end of the chain. `PlayButton` is the one filled circle in the
      // product and the control the whole accent exists for, so it is the
      // widget where reading `AppColors.accent` instead of `context.music`
      // would be most visible and least likely to throw.
      //
      // It takes `field` rather than `base`, and asserting *both* halves of
      // that matters. `isNot(AppColors.accent)` alone would still pass for a
      // widget that had quietly gone back to the mark, and on the dark ground —
      // where mark and field land within a percent of each other — nobody would
      // see the difference until the lights came on and the button turned into
      // a near-black disc with a white glyph, beneath a shelf of cards in the
      // record's actual colour.
      await pump(
        tester,
        accent: crimson,
        child: PlayButton(isPlaying: false, onPressed: () {}),
      );

      final circle = tester.widget<Container>(
        find.descendant(
          of: find.byType(PlayButton),
          matching: find.byType(Container),
        ),
      );
      final decoration = circle.decoration! as BoxDecoration;
      expect(decoration.shape, BoxShape.circle);
      expect(decoration.color, crimson.field);
      expect(decoration.color, isNot(crimson.base));
      expect(decoration.color, isNot(AppColors.accent));
    });
  });

  group('the ground reaches the interface too', () {
    // Same chain, other half of the palette. The accent's failure mode is an
    // interface that has quietly stopped following the music; the ground's is
    // an interface that has quietly stopped being readable, and it is the
    // easier of the two to ship: `AppTheme.light()` can produce a perfectly
    // correct `ColorScheme` and a `MusicTheme` still carrying every dark value,
    // and nothing throws. The page paints white and every widget that reads a
    // slot paints near-black type on it.
    testWidgets('the light theme carries the light ground on the extension', (
      tester,
    ) async {
      late BuildContext captured;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                captured = context;
                return const SizedBox();
              },
            ),
          ),
        ),
      );

      final music = captured.music;
      expect(music.canvas, GroundPalette.light.canvas);
      expect(music.textPrimary, GroundPalette.light.textPrimary);
      expect(music.surfaceRaised, GroundPalette.light.surfaceRaised);
      expect(music.negative, GroundPalette.light.negative);

      // And it is genuinely the other one, not a coincidence of two slots.
      expect(music.canvas, isNot(AppColors.canvas));
      expect(music.textPrimary, isNot(AppColors.textPrimary));

      // The Material half has to agree with the extension half. A window whose
      // scaffold is white and whose `colorScheme.onSurface` is near-white is
      // the same bug wearing a different hat.
      final theme = Theme.of(captured);
      expect(theme.brightness, Brightness.light);
      expect(theme.scaffoldBackgroundColor, GroundPalette.light.canvas);
      expect(theme.colorScheme.onSurface, GroundPalette.light.textPrimary);
    });

    testWidgets('the dark theme is untouched by any of it', (tester) async {
      late BuildContext captured;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                captured = context;
                return const SizedBox();
              },
            ),
          ),
        ),
      );

      final music = captured.music;
      expect(music.canvas, AppColors.canvas);
      expect(music.textPrimary, AppColors.textPrimary);
      expect(music.textSecondary, AppColors.textSecondary);
      expect(music.artworkPlaceholder, AppColors.artworkPlaceholder);
    });

    testWidgets('one seed, two grounds, two accents', (tester) async {
      // `app.dart` normalises the seed once per ground and hands each theme its
      // own answer. A regression that built both from one palette would look
      // completely fine in dark mode and put a bright yellow accent on a white
      // page.
      Future<Color> accentUnder(ThemeData theme) async {
        late BuildContext captured;
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  captured = context;
                  return const SizedBox();
                },
              ),
            ),
          ),
        );
        // The second call travels from the first theme rather than cutting to
        // it, because that is what putting the ground on a `ThemeExtension`
        // buys. Settle, or this reads the first frame of the cross-fade.
        await tester.pumpAndSettle();
        return captured.music.accent;
      }

      const yellow = Color(0xFFE7B23C);
      final onDark = await accentUnder(
        AppTheme.dark(
          accent: AccentPalette.from(yellow, ground: GroundPalette.dark),
        ),
      );
      final onLight = await accentUnder(
        AppTheme.light(
          accent: AccentPalette.from(yellow, ground: GroundPalette.light),
        ),
      );

      expect(onDark, isNot(onLight));
      expect(
        contrastRatio(onDark, GroundPalette.dark.canvas),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        contrastRatio(onLight, GroundPalette.light.canvas),
        greaterThanOrEqualTo(4.5),
      );
    });
  });

  group('ThemeController', () {
    late AppDatabase db;

    setUp(() => db = AppDatabase.openInMemory());
    tearDown(() => db.dispose());

    test('follows the system until told otherwise', () {
      // Somebody who has already told their operating system which appearance
      // they want has not asked to be asked again. Defaulting to dark would be
      // an argument about what the app should look like, not a reason to
      // override a preference already expressed.
      final theme = ThemeController(database: db);
      addTearDown(theme.dispose);

      expect(theme.mode, ThemeMode.system);

      theme.setMode(ThemeMode.light);
      expect(theme.mode, ThemeMode.light);
    });

    test('the choice outlives the process', () {
      ThemeController(database: db)
        ..setMode(ThemeMode.light)
        ..dispose();

      final second = ThemeController(database: db);
      addTearDown(second.dispose);
      expect(second.mode, ThemeMode.light);
    });

    test('a value nobody wrote falls back to following the system', () {
      // Stored by name rather than by index, so a value the enum no longer has
      // — or a fresh install with nothing stored at all — degrades to the
      // default instead of throwing on startup or, worse, resolving to
      // whichever mode happens to sit at that index now.
      expect(ThemeController(database: db).mode, ThemeMode.system);
    });

    test('setting the mode it is already on notifies nobody', () {
      // `app.dart` watches this through a `Selector` sitting above every
      // navigator in the product. A controller that notified on every tap of
      // the already-selected row would rebuild `MaterialApp` for nothing.
      final theme = ThemeController(database: db);
      addTearDown(theme.dispose);

      var notifications = 0;
      theme.addListener(() => notifications++);

      theme.setMode(ThemeMode.system);
      expect(notifications, 0);

      theme.setMode(ThemeMode.dark);
      expect(notifications, 1);
    });
  });

  group('MusicTheme.lerp', () {
    test('the accent travels between two records rather than cutting', () {
      // This is the only reason the accent lives in a theme extension at all:
      // `MaterialApp` animates a theme change, and `lerp` is what turns a track
      // change into a 200ms cross-fade. A `lerp` that returned an endpoint —
      // the easiest possible mistake, and one no analyzer or screen-free test
      // would catch — would leave the colour snapping, which is silent.
      final signal = MusicTheme.of(AccentPalette.signal);
      final red = MusicTheme.of(crimson);

      expect(signal.lerp(red, 0).accent, signal.accent);
      expect(signal.lerp(red, 1).accent, red.accent);

      final half = signal.lerp(red, 0.5);
      expect(half.accent, Color.lerp(signal.accent, red.accent, 0.5));
      expect(half.accent, isNot(signal.accent));
      expect(half.accent, isNot(red.accent));

      // Every accent-bearing slot has to make the trip, not just the base one:
      // a selected row whose wash cut while the play button faded would pull
      // the composition apart for the length of the transition.
      expect(
        half.accentWash,
        Color.lerp(signal.accentWash, red.accentWash, 0.5),
      );
      expect(
        half.nowPlaying,
        Color.lerp(signal.nowPlaying, red.nowPlaying, 0.5),
      );
      expect(half.lossless, Color.lerp(signal.lossless, red.lossless, 0.5));
    });
  });
}
