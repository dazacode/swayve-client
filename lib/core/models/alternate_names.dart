/// The other names a piece of music goes by.
///
/// A song has one canonical title — the one its own metadata states, in the
/// script whoever released it chose — and that title is never edited, never
/// overwritten and never replaced by anything in this file. What lives here is
/// a *second* layer laid beside it: the same name romanized, the same name
/// translated, and whatever aliases a source happened to publish.
///
/// The distinction matters more than it looks. A library that "helpfully"
/// rewrites おやすみがこわい to *I'm Afraid to Sleep* has destroyed the only
/// name the record actually has, and no amount of switching a display
/// preference back gets it returned. So the original stays canonical on
/// [Track] itself, this sits alongside it, and every screen chooses which to
/// show. Search reads both without asking anybody's preference, because
/// somebody typing the English of a Japanese title is still looking for that
/// song.
///
/// ## Why one JSON column rather than eight
///
/// Stored as a single JSON blob on the row rather than as a column per field,
/// and that is a deliberate trade against queryability. Nothing in this app
/// filters in SQL on a romanized album name — search walks the track list in
/// memory and always has — so the column would buy nothing, while eight
/// columns would mean a migration every time a source turns out to publish a
/// ninth kind of name. The blob widens without one.
///
/// Every field is nullable and [aliases] is never null, only empty. A source
/// that says nothing produces an empty [AlternateNames], never a fabricated
/// one: a romanization this app could not compute is absent, not guessed.
library;

import 'dart:convert';

/// Where a particular alternate name came from.
///
/// Kept per-object rather than per-field because it answers a question people
/// genuinely ask of a translated title — *who says?* — and because the three
/// producers have very different standing. A name the service itself published
/// is authoritative. A transliteration this app computed from a table is
/// mechanical and reliable within its script. A machine translation is a guess,
/// and the interface should never present it with the same confidence as the
/// other two.
enum NameOrigin {
  /// Published by the library the track came from — a plugin's own payload, or
  /// a tag written into the file. Trusted first, always.
  source('source'),

  /// Computed on this device by table-driven transliteration. Deterministic,
  /// offline, and correct within the scripts it covers.
  transliterated('transliterated'),

  /// Returned by a translation service. A guess, and labelled as one wherever
  /// it is shown at full size.
  translated('translated');

  const NameOrigin(this.wireName);

  /// The spelling used in JSON. Written out rather than derived from [name] so
  /// that renaming a constant cannot silently orphan every row already stored.
  final String wireName;

  static NameOrigin? fromWire(String? wire) {
    for (final value in values) {
      if (value.wireName == wire) return value;
    }
    return null;
  }
}

/// The alternate names known for one track.
///
/// Immutable, and merged rather than replaced — see [mergedWith]. A track
/// picks up a romanization from the transliterator on import and a translation
/// from a service days later, and the second arriving must not discard the
/// first.
class AlternateNames {
  const AlternateNames({
    this.romanizedTitle,
    this.translatedTitle,
    this.romanizedArtist,
    this.translatedArtist,
    this.romanizedAlbum,
    this.translatedAlbum,
    this.aliases = const [],
    this.origins = const {},
  });

  /// Nothing known. A `const` singleton rather than a nullable field on
  /// [Track], so that every caller can ask for `.aliases` without a null check
  /// and the "no alternates" case is one object rather than one per row.
  static const empty = AlternateNames();

  final String? romanizedTitle;
  final String? translatedTitle;
  final String? romanizedArtist;
  final String? translatedArtist;
  final String? romanizedAlbum;
  final String? translatedAlbum;

  /// Any other name this music goes by — a service's alternate spellings, a
  /// release's other titles, an artist's other names. Free-form and unordered:
  /// this is the bucket for names that do not fit the six fields above, and
  /// search reads it exactly as it reads them.
  final List<String> aliases;

  /// Which producer supplied which field, keyed by field name
  /// (`romanizedTitle`, `translatedArtist`, …). Sparse — a field with no entry
  /// has no recorded origin, which is not the same as having no value.
  final Map<String, NameOrigin> origins;

  bool get isEmpty =>
      romanizedTitle == null &&
      translatedTitle == null &&
      romanizedArtist == null &&
      translatedArtist == null &&
      romanizedAlbum == null &&
      translatedAlbum == null &&
      aliases.isEmpty;

  bool get isNotEmpty => !isEmpty;

  /// Every distinct name in here, for a caller that only wants the strings —
  /// which is what the search index wants. Nulls and blanks are dropped;
  /// nothing is de-duplicated here because the index normalises before it
  /// compares and two names differing only in punctuation are one entry to it
  /// and two to this.
  List<String> get allNames => [
        for (final name in [
          romanizedTitle,
          translatedTitle,
          romanizedArtist,
          translatedArtist,
          romanizedAlbum,
          translatedAlbum,
          ...aliases,
        ])
          if (name != null && name.trim().isNotEmpty) name,
      ];

  /// This, with anything [other] knows that this does not.
  ///
  /// Field-by-field, and **this wins every contested field**. That direction is
  /// the whole point: the caller holding the more trustworthy set calls
  /// `trusted.mergedWith(guessed)`, and a machine translation can fill a hole
  /// but can never overwrite a name the service itself published. A merge that
  /// let the newest writer win would mean a background translation pass
  /// quietly degrading metadata that arrived correct.
  AlternateNames mergedWith(AlternateNames other) {
    if (other.isEmpty) return this;
    if (isEmpty) return other;
    return AlternateNames(
      romanizedTitle: romanizedTitle ?? other.romanizedTitle,
      translatedTitle: translatedTitle ?? other.translatedTitle,
      romanizedArtist: romanizedArtist ?? other.romanizedArtist,
      translatedArtist: translatedArtist ?? other.translatedArtist,
      romanizedAlbum: romanizedAlbum ?? other.romanizedAlbum,
      translatedAlbum: translatedAlbum ?? other.translatedAlbum,
      aliases: [
        ...aliases,
        for (final alias in other.aliases)
          if (!aliases.contains(alias)) alias,
      ],
      // The same direction, one level down: an origin already recorded here
      // describes the value being kept, so it must survive with it.
      origins: {...other.origins, ...origins},
    );
  }

  AlternateNames copyWith({
    String? romanizedTitle,
    String? translatedTitle,
    String? romanizedArtist,
    String? translatedArtist,
    String? romanizedAlbum,
    String? translatedAlbum,
    List<String>? aliases,
    Map<String, NameOrigin>? origins,
  }) {
    return AlternateNames(
      romanizedTitle: romanizedTitle ?? this.romanizedTitle,
      translatedTitle: translatedTitle ?? this.translatedTitle,
      romanizedArtist: romanizedArtist ?? this.romanizedArtist,
      translatedArtist: translatedArtist ?? this.translatedArtist,
      romanizedAlbum: romanizedAlbum ?? this.romanizedAlbum,
      translatedAlbum: translatedAlbum ?? this.translatedAlbum,
      aliases: aliases ?? this.aliases,
      origins: origins ?? this.origins,
    );
  }

  /// The stored form. Sparse on purpose — a track with one romanized title
  /// should not carry six nulls and an empty list into every row of the
  /// database, and the reader below treats absence and null identically.
  Map<String, Object?> toJson() => {
        if (romanizedTitle != null) 'romanizedTitle': romanizedTitle,
        if (translatedTitle != null) 'translatedTitle': translatedTitle,
        if (romanizedArtist != null) 'romanizedArtist': romanizedArtist,
        if (translatedArtist != null) 'translatedArtist': translatedArtist,
        if (romanizedAlbum != null) 'romanizedAlbum': romanizedAlbum,
        if (translatedAlbum != null) 'translatedAlbum': translatedAlbum,
        if (aliases.isNotEmpty) 'aliases': aliases,
        if (origins.isNotEmpty)
          'origins': {
            for (final entry in origins.entries) entry.key: entry.value.wireName,
          },
      };

  static AlternateNames fromJson(Map<String, Object?> json) {
    String? text(String key) {
      final value = json[key];
      if (value is! String) return null;
      final trimmed = value.trim();
      return trimmed.isEmpty ? null : trimmed;
    }

    return AlternateNames(
      romanizedTitle: text('romanizedTitle'),
      translatedTitle: text('translatedTitle'),
      romanizedArtist: text('romanizedArtist'),
      translatedArtist: text('translatedArtist'),
      romanizedAlbum: text('romanizedAlbum'),
      translatedAlbum: text('translatedAlbum'),
      aliases: [
        for (final alias in (json['aliases'] as List<Object?>?) ?? const [])
          if (alias is String && alias.trim().isNotEmpty) alias.trim(),
      ],
      origins: {
        for (final entry
            in ((json['origins'] as Map<Object?, Object?>?) ?? const {})
                .entries)
          if (entry.key is String &&
              NameOrigin.fromWire(entry.value as String?) != null)
            entry.key as String: NameOrigin.fromWire(entry.value as String?)!,
      },
    );
  }

  /// The database column, as text. Null for an empty set so that the
  /// overwhelmingly common case — a library of English-titled files — stores
  /// nothing at all rather than the string `{}` on every row.
  String? encode() => isEmpty ? null : jsonEncode(toJson());

  /// Reads [encoded] back, and answers [empty] for anything it cannot parse.
  ///
  /// Deliberately forgiving. This column is written by a translation service
  /// and by plugin payloads, and a single malformed blob must degrade to "no
  /// alternate names for this song" rather than taking a library load down with
  /// it. Nothing here is load-bearing for playback.
  static AlternateNames decode(String? encoded) {
    if (encoded == null || encoded.trim().isEmpty) return empty;
    try {
      final decoded = jsonDecode(encoded);
      if (decoded is! Map<String, Object?>) return empty;
      return fromJson(decoded);
    } on FormatException {
      return empty;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is AlternateNames &&
      other.romanizedTitle == romanizedTitle &&
      other.translatedTitle == translatedTitle &&
      other.romanizedArtist == romanizedArtist &&
      other.translatedArtist == translatedArtist &&
      other.romanizedAlbum == romanizedAlbum &&
      other.translatedAlbum == translatedAlbum &&
      _sameList(other.aliases, aliases);

  static bool _sameList(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
        romanizedTitle,
        translatedTitle,
        romanizedArtist,
        translatedArtist,
        romanizedAlbum,
        translatedAlbum,
        Object.hashAll(aliases),
      );
}
