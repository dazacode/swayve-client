import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../app/theme/platform.dart';

/// What a finger needs, and what a cursor doesn't.
///
/// The app's tokens describe how things *look*, and they are shared by every
/// platform on purpose — one palette, one type scale, so the product looks like
/// itself everywhere. This file is the other half: how big a thing has to be
/// before a thumb can hit it, and whether pressing it should ripple.
///
/// Those are not styling decisions and they are not shared. A 32-pixel target
/// is fine under a mouse, which lands where it is pointed, and is a miss under
/// a thumb, which lands within about a centimetre of where it meant to. So the
/// numbers here are gated on [isPhone] and every one of them collapses to the
/// previous behaviour on a desktop.
///
/// ## Which question each rule asks
///
/// Two different questions are being asked here and they have two different
/// answers, which is worth stating because getting them the wrong way round is
/// silent.
///
/// *Whether* the touch rules apply at all is a question about the hardware, and
/// [isPhone] answers it. It cannot be the convention: `MUSICSYNC_UI` exists so
/// the Apple layout can be looked at on a Windows machine, and if that flag
/// switched on 48-pixel targets and ink splashes it would change the shipping
/// desktop build in order to preview the phone one. The desktop is finished and
/// is not part of this pass.
///
/// *Which* touch rules apply is a question about the conventions, and
/// [AppPlatform.isCupertino] answers it — so a preview that is pretending to be
/// an iPhone gets Apple's 44 and Apple's no-ripple rather than Android's.
///
/// The seam between them is [_preview], the one flag that opts a desktop into
/// this file at all, off unless it is named.
abstract final class AppTouch {
  /// True only on a real phone or tablet.
  ///
  /// Windows, macOS and web are all false, which is what keeps every rule below
  /// out of the desktop shell without each caller having to remember to ask.
  ///
  /// The one exception is [_preview], which exists because otherwise none of
  /// this pass can be looked at without a phone in your hand. `MUSICSYNC_UI`
  /// already forces the *layout* onto a desktop for exactly that reason, and it
  /// deliberately stops at styling: it cannot switch on ink, targets or swipe
  /// gestures, because it is also the flag somebody might leave set while
  /// building the shipping Windows app. So the touch rules get their own flag,
  /// off unless it is asked for by name:
  ///
  ///     flutter run -d windows --dart-define=MUSICSYNC_UI=cupertino \
  ///                            --dart-define=MUSICSYNC_TOUCH=true
  ///
  /// A `const` read of an unset define is a compile-time `false`, so on an
  /// ordinary desktop build every branch below this is dead code the compiler
  /// removes rather than a test the app performs.
  static bool get isPhone =>
      _preview || (!kIsWeb && (Platform.isIOS || Platform.isAndroid));

  /// Forces the touch rules on, for reviewing the phone build from a desktop.
  static const bool _preview =
      bool.fromEnvironment('MUSICSYNC_TOUCH');

  /// True on Android, where a touch that doesn't ripple reads as a dead build.
  ///
  /// The app disables ink globally — `AppTheme` sets `NoSplash.splashFactory`
  /// — and the reason given is that a spreading ripple under a dense track
  /// table is noise. That is a correct judgement about a desktop table and the
  /// wrong one for Android, where the ripple is the platform's entire language
  /// for "that press registered". iOS says the same thing by darkening the row
  /// instead, which is why this is Android-only rather than "not Apple".
  /// Asked of [AppPlatform.conventions] rather than of the hardware, so that a
  /// desktop preview under `MUSICSYNC_UI=cupertino` correctly shows no ripple
  /// instead of showing Android's. On a real device the two agree, because an
  /// iPhone is the only thing that reports Cupertino conventions unasked.
  static bool get usesInk => isPhone && !AppPlatform.isCupertino;

  /// The smallest a tappable thing is allowed to be.
  ///
  /// 44 is Apple's floor and 48 is Android's, both measured as the *hit* area
  /// rather than the glyph inside it: an 18-pixel heart in a 48-pixel box is
  /// still an 18-pixel heart, and growing the box is invisible until you miss.
  ///
  /// On a desktop this returns [pointerTarget], which is the 32 the rows were
  /// already built to, so nothing on Windows moves.
  /// Asked of the conventions rather than the hardware, for the same reason as
  /// [usesInk]: a desktop preview should show Apple's 44 when it is pretending
  /// to be an iPhone, not Android's 48.
  static double get minTarget {
    if (!isPhone) return pointerTarget;
    return AppPlatform.isCupertino ? appleTarget : androidTarget;
  }

  /// Apple's Human Interface Guidelines minimum.
  static const double appleTarget = 44;

  /// Android's Material accessibility minimum.
  static const double androidTarget = 48;

  /// What a mouse needs, which is only enough to aim at.
  static const double pointerTarget = 32;

  /// The row-level version of [minTarget].
  ///
  /// A list row has to clear the target too, or the row is tappable and the
  /// controls inside it are not. Kept separate because a row grows by padding
  /// and a button grows by its box, and conflating them made every row 48 tall
  /// on Android even where the artwork already made it 60.
  static double rowMinHeight(double contentHeight) =>
      contentHeight >= minTarget ? contentHeight : minTarget;

  const AppTouch._();
}
