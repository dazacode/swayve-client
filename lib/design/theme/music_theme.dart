import 'package:flutter/material.dart';

import '../tokens/app_colors.dart';

/// Product tokens that Material's theme has no concept of.
///
/// `ThemeData` can describe a button and a divider; it has nothing to say about
/// what colour "on device" is, or which surface the transport strip sits on.
/// Those live here so that no widget ever reaches for a raw `Color(0xFF…)` to
/// express a product idea.
///
/// Reached through [MusicThemeX.music] on `BuildContext`.
@immutable
class MusicTheme extends ThemeExtension<MusicTheme> {
  const MusicTheme({
    required this.playerSurface,
    required this.playerBorder,
    required this.nowPlaying,
    required this.onDevice,
    required this.syncing,
    required this.offline,
    required this.lossless,
    required this.rowHover,
    required this.rowSelected,
    required this.artworkPlaceholder,
    required this.artworkPlaceholderMark,
  });

  /// The desktop transport strip and the phone's mini player. Deliberately its
  /// own slot rather than reusing `surface`: the player is the one piece of
  /// chrome that never goes away, and it should be able to separate itself from
  /// the content without a shadow.
  final Color playerSurface;

  /// The single hairline above the player.
  final Color playerBorder;

  /// The currently playing row, and the equaliser glyph beside it.
  final Color nowPlaying;

  /// Downloaded and available without the computer.
  final Color onDevice;

  /// A transfer in flight.
  final Color syncing;

  /// On the computer, not on this device.
  final Color offline;

  /// Lossless and hi-res quality marks.
  ///
  /// The accent, not the positive green. Lossless is a *tier*, not a success
  /// state — nothing succeeded when a file turned out to be FLAC — and painting
  /// it green was the stock semantic reflex: the one place a second hue
  /// appeared beside Signal Blue for no reason a reader could name. The badge
  /// already says the word "LOSSLESS", which is what carries the meaning; the
  /// colour only has to say "this is worth noticing", and that is the accent's
  /// entire job.
  final Color lossless;

  /// Pointer hover on a row. An overlay, so it works over artwork too.
  final Color rowHover;

  /// A selected row or destination.
  final Color rowSelected;

  /// The flat fill behind missing artwork, and the glyph inside it.
  final Color artworkPlaceholder;
  final Color artworkPlaceholderMark;

  /// The dark scheme — the only one the product ships.
  ///
  /// There is no light theme, and that is a design decision rather than an
  /// omission: album artwork is photographic and reads against black the way a
  /// record sleeve reads against a shelf. A light build would need a second set
  /// of artwork treatments to look like anything.
  static const dark = MusicTheme(
    playerSurface: AppColors.surface,
    playerBorder: AppColors.divider,
    nowPlaying: AppColors.accent,
    onDevice: AppColors.positive,
    syncing: AppColors.accent,
    offline: AppColors.textDisabled,
    lossless: AppColors.accent,
    rowHover: AppColors.hoverOverlay,
    rowSelected: AppColors.accentWash,
    artworkPlaceholder: AppColors.artworkPlaceholder,
    artworkPlaceholderMark: AppColors.artworkPlaceholderMark,
  );

  @override
  MusicTheme copyWith({
    Color? playerSurface,
    Color? playerBorder,
    Color? nowPlaying,
    Color? onDevice,
    Color? syncing,
    Color? offline,
    Color? lossless,
    Color? rowHover,
    Color? rowSelected,
    Color? artworkPlaceholder,
    Color? artworkPlaceholderMark,
  }) {
    return MusicTheme(
      playerSurface: playerSurface ?? this.playerSurface,
      playerBorder: playerBorder ?? this.playerBorder,
      nowPlaying: nowPlaying ?? this.nowPlaying,
      onDevice: onDevice ?? this.onDevice,
      syncing: syncing ?? this.syncing,
      offline: offline ?? this.offline,
      lossless: lossless ?? this.lossless,
      rowHover: rowHover ?? this.rowHover,
      rowSelected: rowSelected ?? this.rowSelected,
      artworkPlaceholder: artworkPlaceholder ?? this.artworkPlaceholder,
      artworkPlaceholderMark:
          artworkPlaceholderMark ?? this.artworkPlaceholderMark,
    );
  }

  @override
  MusicTheme lerp(covariant MusicTheme? other, double t) {
    if (other == null) return this;
    return MusicTheme(
      playerSurface: Color.lerp(playerSurface, other.playerSurface, t)!,
      playerBorder: Color.lerp(playerBorder, other.playerBorder, t)!,
      nowPlaying: Color.lerp(nowPlaying, other.nowPlaying, t)!,
      onDevice: Color.lerp(onDevice, other.onDevice, t)!,
      syncing: Color.lerp(syncing, other.syncing, t)!,
      offline: Color.lerp(offline, other.offline, t)!,
      lossless: Color.lerp(lossless, other.lossless, t)!,
      rowHover: Color.lerp(rowHover, other.rowHover, t)!,
      rowSelected: Color.lerp(rowSelected, other.rowSelected, t)!,
      artworkPlaceholder:
          Color.lerp(artworkPlaceholder, other.artworkPlaceholder, t)!,
      artworkPlaceholderMark:
          Color.lerp(artworkPlaceholderMark, other.artworkPlaceholderMark, t)!,
    );
  }
}

extension MusicThemeX on BuildContext {
  /// The product tokens.
  ///
  /// Falls back to [MusicTheme.dark] rather than throwing, so a widget can be
  /// pumped in a test without a full `MaterialApp` around it.
  MusicTheme get music =>
      Theme.of(this).extension<MusicTheme>() ?? MusicTheme.dark;
}
