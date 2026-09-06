import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/app/shell/desktop_shell.dart';
import 'package:music_sync/app/theme/platform.dart';

/// Which modifier the desktop's navigation chords are held down with.
///
/// The bug this file exists for was not a missing feature but a
/// *disagreement*: `desktop_top_bar.dart` printed `⌘K` on the search control
/// whenever the interface followed Apple's conventions, while the shell bound
/// the same command to Ctrl+K everywhere. On a Mac the hint named a chord that
/// did nothing and the chord that worked was named nowhere.
///
/// Written as a pure rule first, the way `apple_material_test.dart` writes the
/// material and Windows-release rules, because the real getter reads the real
/// OS and can only ever give one answer on the machine running the suite.
({bool control, bool meta}) modifierFor({required bool isApple}) =>
    (control: !isApple, meta: isApple);

void main() {
  /// Every key the shell binds: the search chord, the preferences chord, and
  /// the nine destinations.
  const bound = <LogicalKeyboardKey>[
    LogicalKeyboardKey.keyK,
    LogicalKeyboardKey.comma,
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5,
    LogicalKeyboardKey.digit6,
    LogicalKeyboardKey.digit7,
    LogicalKeyboardKey.digit8,
    LogicalKeyboardKey.digit9,
  ];

  group('choosing the modifier by platform', () {
    test('Apple platforms get Command', () {
      final modifier = modifierFor(isApple: true);
      expect(modifier.meta, isTrue);
      expect(
        modifier.control,
        isFalse,
        reason: 'Ctrl on a Mac is the text-editing modifier, not the app one',
      );
    });

    test('everything else keeps Ctrl', () {
      final modifier = modifierFor(isApple: false);
      expect(modifier.control, isTrue);
      expect(modifier.meta, isFalse, reason: 'Win+K belongs to the shell');
    });

    test('it is never both, and never neither', () {
      // A bare key would be swallowed before the search field ever saw it, and
      // two modifiers would be a chord nobody has been told about.
      for (final isApple in [true, false]) {
        final modifier = modifierFor(isApple: isApple);
        expect(modifier.control ^ modifier.meta, isTrue);
      }
    });
  });

  group('shellChord on the machine running these tests', () {
    test('agrees with the rule', () {
      final expected = modifierFor(isApple: AppPlatform.isCupertino);
      final chord = shellChord(LogicalKeyboardKey.keyK);
      expect(chord.control, expected.control);
      expect(chord.meta, expected.meta);
    });

    test('asks the same question the printed hint asks', () {
      // `_Shortcut` in `desktop_top_bar.dart` prints ⌘K exactly when
      // `AppPlatform.isCupertino`, so the binding has to turn on the Command
      // modifier under exactly the same condition or the hint is lying again.
      // Deliberately not `isAppleDevice`: the label is a styling decision, so
      // a `MUSICSYNC_UI=cupertino` preview that is shown ⌘K must also be given
      // ⌘K.
      expect(shellChord(LogicalKeyboardKey.keyK).meta, AppPlatform.isCupertino);
    });

    test('a real Mac gets Command rather than Ctrl', () {
      // The regression itself, stated in the terms the bug report used. Inert
      // on the Windows and Linux runners, which is why the line below is here
      // as well.
      if (Platform.isMacOS) {
        expect(shellChord(LogicalKeyboardKey.keyK).meta, isTrue);
        expect(shellChord(LogicalKeyboardKey.keyK).control, isFalse);
      } else if (!Platform.isIOS) {
        expect(shellChord(LogicalKeyboardKey.keyK).control, isTrue);
        expect(shellChord(LogicalKeyboardKey.keyK).meta, isFalse);
      }
    });

    test('every chord in the shell carries the same modifier', () {
      // Eleven bindings, one decision. The failure this catches is the obvious
      // one: fixing ⌘K by hand and leaving the nine digits and the comma on
      // Ctrl, which would be a Mac where search is ⌘K and Settings is Ctrl+,.
      final search = shellChord(LogicalKeyboardKey.keyK);
      for (final key in bound) {
        final chord = shellChord(key);
        expect(chord.trigger, key);
        expect(chord.control, search.control, reason: '$key');
        expect(chord.meta, search.meta, reason: '$key');
        expect(chord.shift, isFalse, reason: '$key');
        expect(chord.alt, isFalse, reason: '$key');
      }
    });
  });
}
