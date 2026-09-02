/// Folding titles and artist credits down to what the resolver compares.
///
/// This is a different job from `core/localization/search_text.dart`'s
/// `normalizeForSearch`, which this file calls into for the underlying
/// case/unicode/punctuation/`feat.` work rather than redoing it. That
/// function is built for a search *index*: it deletes anything that
/// describes a release rather than a song, including "Remix" and "Live",
/// because for finding a track those words are noise on the query side too.
///
/// The resolver wants the opposite for exactly those words. "Bloom" and
/// "Bloom (Extended Intro Mix)" are related songs, not interchangeable
/// strings, and confusing them is the bug this whole feature exists to fix
/// (see the spec's §6, §10). So [extractVersion] pulls a version descriptor
/// out *before* anything gets deleted, canonicalizes it, and hands back a
/// title with the descriptor removed and the descriptor itself as a separate
/// field the scorer weighs on its own axis.
library;

import '../../localization/search_text.dart';

/// A title, taken apart into the part that names the song and the part that
/// says which recording of it this is.
class NormalizedTitle {
  const NormalizedTitle({required this.core, this.version});

  /// The song's name, normalized, with any version descriptor removed.
  final String core;

  /// One of [versionVocabulary]'s canonical tags, or null when the title
  /// carried no recognisable version descriptor at all — which is the
  /// ordinary case and says nothing about whether this is the "main"
  /// version, only that the title didn't say.
  final String? version;
}

/// The version descriptors the resolver recognises, each mapped from every
/// spelling of it this app is likely to meet to one canonical tag.
///
/// Deliberately not exhaustive — an unrecognised descriptor is left in the
/// core title rather than dropped, so a title the vocabulary doesn't cover
/// still compares as itself rather than as a mismatch against nothing.
const Map<String, List<String>> versionVocabulary = {
  'extended mix': [
    'extended mix',
    'extended intro mix',
    'extended version',
    'extended edit',
    'club mix',
    'extended',
  ],
  'radio edit': ['radio edit', 'radio mix', 'radio version'],
  'remix': ['remix', 'rmx', 'rework', 'edit'],
  'remaster': ['remaster', 'remastered'],
  'demo': ['demo'],
  'live': ['live'],
  'instrumental': ['instrumental'],
  'acoustic': ['acoustic'],
  'sped up': ['sped up', 'speed up', 'nightcore'],
  'slowed': ['slowed', 'slowed down', 'slowed + reverb', 'slowed and reverb'],
};

final RegExp _bracketedGroup = RegExp(r'[\(\[\{]([^\(\)\[\]\{\}]*)[\)\]\}]');
final RegExp _trailingDashSuffix = RegExp(r'\s-\s+([^-]*)$');

/// Splits [rawTitle] into its core name and version descriptor.
///
/// Looks at a trailing bracketed group first — `"Bloom (Extended Intro
/// Mix)"` — then a trailing ` - Extended Mix` suffix, the two shapes titles
/// in the wild actually use. The first phrase that matches an entry in
/// [versionVocabulary] wins; anything else in brackets is left alone, since
/// it might be a featured artist or a real subtitle rather than a version.
NormalizedTitle extractVersion(String rawTitle) {
  String? version;
  var withoutVersion = rawTitle;

  final bracket = _bracketedGroup.firstMatch(rawTitle);
  if (bracket != null) {
    final tag = _canonicalVersion(bracket.group(1)!);
    if (tag != null) {
      version = tag;
      withoutVersion = rawTitle
          .replaceRange(bracket.start, bracket.end, ' ')
          .trim();
    }
  }

  if (version == null) {
    final dash = _trailingDashSuffix.firstMatch(rawTitle);
    if (dash != null) {
      final tag = _canonicalVersion(dash.group(1)!);
      if (tag != null) {
        version = tag;
        withoutVersion = rawTitle.substring(0, dash.start).trim();
      }
    }
  }

  return NormalizedTitle(
    core: normalizeForSearch(withoutVersion),
    version: version,
  );
}

String? _canonicalVersion(String phrase) {
  final normalized = normalizeForSearch(phrase);
  if (normalized.isEmpty) return null;
  for (final entry in versionVocabulary.entries) {
    for (final spelling in entry.value) {
      if (normalizeForSearch(spelling) == normalized) return entry.key;
    }
  }
  return null;
}

/// Folds an artist credit the way [normalizeForSearch] does, plus the one
/// thing that function leaves alone: a bare `+` joining two names.
/// `normalizeForSearch` already turns `&` into ` and `; `+` falls through its
/// punctuation pass as plain noise and would otherwise make "Sultan +
/// Shepard" compare as "sultan shepard" against MusicBrainz's "Sultan &
/// Shepard" (§6's own example).
String normalizeArtistForMatching(String raw) =>
    normalizeForSearch(raw.replaceAll(RegExp(r'\s*\+\s*'), ' and '));
