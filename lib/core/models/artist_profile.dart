/// What the library knows about an artist beyond their songs.
///
/// Artists are derived from tracks rather than stored, so there is no row
/// anywhere that a biography could hang off. This is that row: keyed by the
/// same normalised name `Artist.key` uses, kept in its own table, and joined
/// back on when the groupings are rebuilt.
///
/// Every field is nullable and null means "nothing to say". A profile with
/// nothing set is deleted rather than stored, for the same reason an empty
/// `TrackEdit` is: a row of nulls would mark an artist as having details
/// forever while showing none.
library;

import 'package:sqlite3/sqlite3.dart';

/// Where a profile's text came from.
///
/// It decides what has to appear on screen underneath it, so it is stored
/// rather than inferred: Wikipedia's prose carries an attribution requirement
/// and a sentence somebody typed themselves carries none.
abstract final class ArtistProfileSource {
  static const manual = 'manual';
  static const wikipedia = 'wikipedia';

  static String label(String? source) => switch (source) {
        wikipedia => 'From Wikipedia',
        manual => 'Written here',
        _ => 'Written here',
      };

  const ArtistProfileSource._();
}

/// The parts of a profile that can be claimed by hand.
///
/// Recorded per field rather than as one "this was edited" flag, because the
/// two halves are edited independently: someone writes their own paragraph
/// about a band and still wants the photograph a lookup would find.
abstract final class ArtistProfileField {
  static const name = 'name';
  static const biography = 'biography';
  static const image = 'image';

  const ArtistProfileField._();
}

class ArtistProfile {
  ArtistProfile({
    required this.key,
    this.name,
    this.biography,
    this.source = ArtistProfileSource.manual,
    this.sourceUrl,
    this.imagePath,
    this.imageCredit,
    this.imageLicence,
    this.imageSourceUrl,
    this.manualFields = const {},
    this.fetchedAt,
    DateTime? editedAt,
  }) : editedAt = editedAt ?? DateTime.now();

  /// `name.trim().toLowerCase()`, the same key artists are grouped under.
  final String key;

  /// The name to show, when it should differ from what the tags say — an
  /// artist filed as "beatles, the", or a lookup that found the proper
  /// spelling. Null leaves the tags in charge.
  final String? name;

  final String? biography;

  /// [ArtistProfileSource]. Applies to the text, not to the picture, which
  /// carries its own credit below.
  final String? source;

  /// The article the biography was taken from. Shown as a link, because
  /// crediting the source without saying where it is credits nobody.
  final String? sourceUrl;

  /// Where the picture lives on *this* device. Never sent over the wire — the
  /// phone stores its cached copy in its own storage and fills this in itself.
  final String? imagePath;

  /// Who made the picture, and under what licence. Both are conditions of
  /// using a Commons image, so they travel with it everywhere it goes.
  final String? imageCredit;
  final String? imageLicence;

  /// The file's description page, which is where the full licence text and the
  /// author's own wording live.
  final String? imageSourceUrl;

  /// Which of [ArtistProfileField] were set by hand.
  ///
  /// A later lookup leaves these alone. Someone who took the trouble to write
  /// a paragraph should not lose it to a button that was pressed to fill in
  /// the picture beside it.
  final Set<String> manualFields;

  /// When the online lookup ran. Null for a profile that was only ever typed.
  final DateTime? fetchedAt;

  final DateTime editedAt;

  bool get hasBiography => (biography ?? '').trim().isNotEmpty;
  bool get hasImage => (imagePath ?? '').trim().isNotEmpty;

  bool get isEmpty =>
      (name ?? '').trim().isEmpty &&
      !hasBiography &&
      !hasImage &&
      (sourceUrl ?? '').trim().isEmpty;

  bool get isNotEmpty => !isEmpty;

  bool isManual(String field) => manualFields.contains(field);

  /// The line that must appear wherever the biography does.
  ///
  /// Wikipedia's text is CC BY-SA: showing it obliges us to say where it came
  /// from and under what terms. Text somebody wrote here has no such line,
  /// because there is nobody to credit but them.
  String? get textAttribution {
    if (!hasBiography) return null;
    if (source != ArtistProfileSource.wikipedia) return null;
    return 'From Wikipedia, licensed CC BY-SA';
  }

  /// The credit line for the picture, assembled from whatever Commons gave us.
  ///
  /// Null when there is nothing to credit — a picture chosen off this
  /// computer's own disk belongs to whoever put it there.
  String? get imageAttribution {
    if (!hasImage) return null;
    final parts = <String>[
      if ((imageCredit ?? '').trim().isNotEmpty) imageCredit!.trim(),
      if ((imageLicence ?? '').trim().isNotEmpty) imageLicence!.trim(),
    ];
    if (parts.isEmpty) return null;
    return 'Photo: ${parts.join(' · ')}';
  }

  /// Copies with `clear*` flags, because a null argument means "leave it as it
  /// is" and there has to be some way to say "stop saying this".
  ArtistProfile copyWith({
    String? name,
    String? biography,
    String? source,
    String? sourceUrl,
    String? imagePath,
    String? imageCredit,
    String? imageLicence,
    String? imageSourceUrl,
    Set<String>? manualFields,
    DateTime? fetchedAt,
    bool clearName = false,
    bool clearBiography = false,
    bool clearSourceUrl = false,
    bool clearImage = false,
    bool clearFetchedAt = false,
  }) {
    return ArtistProfile(
      key: key,
      name: clearName ? null : (name ?? this.name),
      biography: clearBiography ? null : (biography ?? this.biography),
      source: source ?? this.source,
      sourceUrl: clearSourceUrl ? null : (sourceUrl ?? this.sourceUrl),
      // The picture and its credit are one thing. Dropping the image while
      // keeping "Photo: someone, CC BY-SA" underneath would credit a
      // photographer for a picture that is no longer on screen.
      imagePath: clearImage ? null : (imagePath ?? this.imagePath),
      imageCredit: clearImage ? null : (imageCredit ?? this.imageCredit),
      imageLicence: clearImage ? null : (imageLicence ?? this.imageLicence),
      imageSourceUrl:
          clearImage ? null : (imageSourceUrl ?? this.imageSourceUrl),
      manualFields: manualFields ?? this.manualFields,
      fetchedAt: clearFetchedAt ? null : (fetchedAt ?? this.fetchedAt),
    );
  }

  static ArtistProfile fromRow(Row row) => ArtistProfile(
        key: row['key'] as String,
        name: row['name'] as String?,
        biography: row['biography'] as String?,
        source: (row['source'] as String?) ?? ArtistProfileSource.manual,
        sourceUrl: row['source_url'] as String?,
        imagePath: row['image_path'] as String?,
        imageCredit: row['image_credit'] as String?,
        imageLicence: row['image_licence'] as String?,
        imageSourceUrl: row['image_source_url'] as String?,
        manualFields: _splitFields(row['manual_fields'] as String?),
        fetchedAt: row['fetched_at'] == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(row['fetched_at'] as int),
        editedAt:
            DateTime.fromMillisecondsSinceEpoch(row['edited_at'] as int? ?? 0),
      );

  /// What the computer sends to a paired phone.
  ///
  /// [imagePath] is deliberately absent: it names a file on whichever machine
  /// wrote it, and a phone told to look at `C:\Users\...` would show nothing
  /// at all. [imageKey] is how the phone asks for the picture instead, and
  /// [manualFields] stays behind because the phone cannot edit any of this.
  ///
  /// [imageAvailable] is the server's answer rather than this object's, since
  /// only the machine holding the file can say whether it is still there.
  Map<String, Object?> toWireJson({
    required String imageKey,
    required bool imageAvailable,
  }) =>
      {
        'key': key,
        'name': name,
        'biography': biography,
        'source': source,
        'sourceUrl': sourceUrl,
        'imageKey': imageKey,
        'hasImage': imageAvailable,
        'imageCredit': imageCredit,
        'imageLicence': imageLicence,
        'imageSourceUrl': imageSourceUrl,
        'fetchedAt': fetchedAt?.millisecondsSinceEpoch,
        'editedAt': editedAt.millisecondsSinceEpoch,
      };

  /// Rebuilds a profile from the wire. [imagePath] is whatever the receiving
  /// device cached for itself, which is the one field it knows better than the
  /// computer does.
  static ArtistProfile fromWireJson(
    Map<String, Object?> json, {
    String? imagePath,
  }) =>
      ArtistProfile(
        key: (json['key'] as String?) ?? '',
        name: json['name'] as String?,
        biography: json['biography'] as String?,
        source: (json['source'] as String?) ?? ArtistProfileSource.manual,
        sourceUrl: json['sourceUrl'] as String?,
        imagePath: imagePath,
        imageCredit: json['imageCredit'] as String?,
        imageLicence: json['imageLicence'] as String?,
        imageSourceUrl: json['imageSourceUrl'] as String?,
        fetchedAt: switch (json['fetchedAt']) {
          final int at => DateTime.fromMillisecondsSinceEpoch(at),
          _ => null,
        },
        editedAt: switch (json['editedAt']) {
          final int at => DateTime.fromMillisecondsSinceEpoch(at),
          _ => null,
        },
      );

  String get manualFieldsColumn => manualFields.isEmpty
      ? ''
      : (manualFields.toList()..sort()).join(',');

  static Set<String> _splitFields(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const {};
    return raw
        .split(',')
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet();
  }

  @override
  String toString() => 'ArtistProfile($key)';
}
