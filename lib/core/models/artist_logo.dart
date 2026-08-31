/// What was learned the last time an artist's wordmark was looked up.
///
/// A wordmark is the artist's name set in their own brand lettering — the
/// transparent PNG a label puts on a poster — and it is the one piece of
/// artwork no music service publishes. Covers come from whoever supplied the
/// song; a wordmark has to be found.
///
/// Every field but [key] and [checkedAt] is nullable, and a row where
/// [logoUrl] is null is not a missing answer: it is the recorded answer
/// "there is no wordmark for this artist". That distinction is the whole
/// reason this is stored rather than resolved on demand — most artists have
/// no wordmark anywhere, and without a negative marker every one of them
/// would go back to the network on every visit to their page, forever.
library;

import 'package:sqlite3/sqlite3.dart';

class ArtistLogo {
  ArtistLogo({
    required this.key,
    this.mbid,
    this.logoUrl,
    this.logoPath,
    this.backgroundColor,
    this.source,
    DateTime? checkedAt,
  }) : checkedAt = checkedAt ?? DateTime.now();

  /// `name.trim().toLowerCase()`, the same key artists are grouped under and
  /// the same key `artist_profiles` uses.
  final String key;

  /// The MusicBrainz artist id this lookup resolved to, when it resolved to
  /// one. Kept so a later run can go straight to the logo provider without
  /// asking MusicBrainz a question it has already answered — and so a second
  /// provider added beside the first has the join key waiting for it.
  ///
  /// Null means the name could not be matched to an artist confidently, which
  /// is a final answer for this spelling of the name.
  final String? mbid;

  /// Where the wordmark was published. Null is the negative marker described
  /// in this file's doc comment: looked up, nothing there.
  final String? logoUrl;

  /// Where the downloaded copy lives on *this* device — the same arrangement
  /// `ArtistProfile.imagePath` has, and for the same reason: the file is this
  /// machine's cache of a picture, not something any other device could use.
  final String? logoPath;

  /// The colour the mark was drawn to sit on, as six hex digits with no
  /// leading `#`, when the provider published one.
  ///
  /// Only Apple Music says. A wordmark is usually one flat colour, and which
  /// colour it is says nothing about the ground it belongs on — a white mark
  /// and a black one are the same brand drawn for opposite pages — so this is
  /// worth keeping rather than inferring from the pixels later.
  final String? backgroundColor;

  /// Which source answered, as a short stable tag.
  ///
  /// Recorded so that a source added later can tell which artists were never
  /// asked. Without it, the only safe response to adding a provider is to
  /// discard every negative row, which is what schema 23 had to do once and
  /// should not have to do again.
  final String? source;

  /// When the lookup ran. The field a future expiry policy would read; nothing
  /// re-checks today, because a brand mark is not a thing that changes weekly
  /// and a wrong answer is corrected by clearing the row, not by waiting.
  final DateTime checkedAt;

  /// True when this row says there is a wordmark to draw.
  bool get hasLogo => (logoUrl ?? '').trim().isNotEmpty;

  ArtistLogo copyWith({
    String? mbid,
    String? logoUrl,
    String? logoPath,
    String? backgroundColor,
    String? source,
    DateTime? checkedAt,
    bool clearLogoPath = false,
  }) => ArtistLogo(
    key: key,
    mbid: mbid ?? this.mbid,
    logoUrl: logoUrl ?? this.logoUrl,
    logoPath: clearLogoPath ? null : (logoPath ?? this.logoPath),
    backgroundColor: backgroundColor ?? this.backgroundColor,
    source: source ?? this.source,
    checkedAt: checkedAt ?? this.checkedAt,
  );

  static ArtistLogo fromRow(Row row) => ArtistLogo(
    key: row['key'] as String,
    mbid: row['mbid'] as String?,
    logoUrl: row['logo_url'] as String?,
    logoPath: row['logo_path'] as String?,
    backgroundColor: row['logo_bg_color'] as String?,
    source: row['logo_source'] as String?,
    checkedAt: DateTime.fromMillisecondsSinceEpoch(
      row['checked_at'] as int? ?? 0,
    ),
  );

  @override
  String toString() => 'ArtistLogo($key, logo: ${hasLogo ? logoUrl : 'none'})';
}
