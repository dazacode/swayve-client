/// Lyrics with Genius annotations, karaoke-synced via LRCLIB — the public
/// entry point everything else in this feature is built to support.
///
/// Modelled on `lib/desktop/metadata/artist_service.dart`: consent is
/// checked before any network call is made, and a failure degrades to
/// "nothing today" rather than throwing into a screen that just wants to
/// show a record spinning. It differs from that file in one important way —
/// this lives in `lib/core`, not `lib/desktop`, because unlike the
/// MusicBrainz and Wikipedia lookups (which only correct the desktop-owned
/// local library), a lyrics view has to work wherever a song is playing,
/// mobile included. Mobile already makes direct network calls for plugin
/// streaming, so reaching Genius and LRCLIB from here is not a new category
/// of behaviour for that platform.
///
/// ## The two halves, and what gates each of them
///
/// LRCLIB needs no consent and no key: a title and an artist is the same
/// shape of question a search box already asks, and nothing about *why* is
/// disclosed. Genius needs both the [SettingKeys.lyricsLookup] switch and
/// the user's own [SettingKeys.geniusApiToken] before it is ever contacted —
/// so a device with lookups off, or with lyrics lookups on but no token yet,
/// still gets plain and synced lyrics from LRCLIB; it just never gets
/// annotations. See [LyricsService.lyricsFor]'s doc comment for exactly how
/// the two halves combine.
library;

import 'dart:convert';

import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import '../database/app_database.dart';
import '../diagnostics/log.dart';
import '../diagnostics/log_event.dart';
import '../localization/search_text.dart';
import '../metadata/resolver/confidence_scorer.dart';
import '../models/track.dart';
import '../plugins/plugin_catalog.dart';
import 'annotation_mapper.dart';
import 'genius_client.dart';
import 'genius_match.dart';
import 'genius_models.dart';
import 'lrc_parser.dart';
import 'lrclib_client.dart';
import 'lrclib_match.dart';
import 'lyrics_document.dart';
import 'lyrics_quality.dart';

/// Below this tier a Genius match is not trusted enough to spend a
/// `referents` call on — see [LyricsService.lyricsFor]'s doc comment for why
/// LRCLIB's own lyrics are shown regardless of where this line falls.
const MatchTier _minimumAnnotationTier = MatchTier.likely;

/// Below this tier, an LRCLIB *search* hit is not trusted as the song
/// playing — see [LyricsService._fetchLrclibSafely]'s doc comment.
///
/// Deliberately the same bar [_minimumAnnotationTier] uses, and for a
/// stricter reason than that one has: a Genius mismatch at worst attaches
/// the wrong song's commentary underneath lyrics that are already right, and
/// a person can see that happened. An LRCLIB search mismatch replaces the
/// lyrics themselves with a different song's — silently, with nothing on
/// screen to say the words don't belong to what's playing — so this asks for
/// the same confidence [LrclibClient.get]'s own exact match effectively
/// guarantees for free.
const MatchTier _minimumLrclibSearchTier = MatchTier.likely;

/// How a lookup turned out.
enum LyricsOutcomeKind {
  /// The Genius half specifically was asked for and isn't available —
  /// lookups are off, or there is no token yet. Only
  /// [LyricsService.useGeniusMatch] returns this: [LyricsService.lyricsFor]
  /// never does, because LRCLIB needs no consent and there is always at
  /// least an LRCLIB-only attempt to make there.
  consentRequired,

  /// Neither source had anything for this song.
  notFound,

  /// A [LyricsDocument] is ready, whether or not it carries annotations.
  found,
}

/// The result of one lyrics lookup.
class LyricsOutcome {
  const LyricsOutcome._(this.kind, this.document);

  const LyricsOutcome.consentRequired()
    : this._(LyricsOutcomeKind.consentRequired, null);
  const LyricsOutcome.notFound() : this._(LyricsOutcomeKind.notFound, null);
  const LyricsOutcome.found(LyricsDocument document)
    : this._(LyricsOutcomeKind.found, document);

  final LyricsOutcomeKind kind;
  final LyricsDocument? document;
}

/// Finds and caches lyrics for whatever is playing.
///
/// Public API another engineer builds a Now Playing view against — see the
/// class doc comment above for the consent model, and [lyricsFor] for the
/// exact flow.
class LyricsService {
  LyricsService(
    this._db, {
    GeniusClient Function(String token)? geniusClientFactory,
    LrclibClient? lrclibClient,
    PluginCatalog? pluginCatalog,
  }) : _geniusClientFactory =
           geniusClientFactory ?? ((token) => GeniusClient(accessToken: token)),
       _lrclib = lrclibClient ?? LrclibClient(),
       _plugins = pluginCatalog;

  final AppDatabase _db;
  final GeniusClient Function(String token) _geniusClientFactory;
  final LrclibClient _lrclib;
  final PluginCatalog? _plugins;

  /// Whether this device may ask Genius to verify a song and fetch its
  /// annotations. Does not gate LRCLIB — see the class doc comment.
  bool get lookupAllowed => _db.getBoolSetting(SettingKeys.lyricsLookup);

  /// The user's own Genius Client Access Token, or null when none has been
  /// entered yet.
  String? get geniusToken {
    final token = _db.getSetting(SettingKeys.geniusApiToken);
    return (token == null || token.trim().isEmpty) ? null : token.trim();
  }

  /// Finds lyrics for [track].
  ///
  /// Reads the cache first, keyed by a normalized `"artist|title"` — the
  /// same normalization `normalizeForSearch` already gives every other
  /// comparison in this app, so "Sultan + Shepard" and "Sultan & Shepard"
  /// share a cache entry rather than each fetching their own. [forceRefresh]
  /// skips that read and always goes back to the network.
  ///
  /// When Genius lookups are off, or there is no token yet, this still tries
  /// LRCLIB on its own: plain and synced lyrics need neither. The result is
  /// [LyricsOutcome.found] with empty `annotations` and a null `matchTier`
  /// when LRCLIB has something, or [LyricsOutcome.notFound] when it does
  /// not.
  ///
  /// When consent and a token are both present, this also searches Genius,
  /// scores every hit with [matchGeniusSong], and only spends a `referents`
  /// call on the best one once it reaches [MatchTier.likely] or better. A
  /// [MatchTier.possible] or [MatchTier.weak] best match still does not
  /// block LRCLIB's lyrics from showing — LRCLIB found its own match
  /// independently, by the same title and artist, and a shaky Genius result
  /// says nothing about whether LRCLIB's is any good.
  ///
  /// Every [GeniusException] or [LrclibException] is caught here and turned
  /// into whichever half of the picture is still available, or into
  /// [LyricsOutcome.notFound] — never into an uncaught exception reaching a
  /// screen that just wants to show a record spinning.
  Future<LyricsOutcome> lyricsFor(
    Track track, {
    bool forceRefresh = false,
  }) async {
    final plugin = _plugins;
    if (plugin != null && plugin.canFetchLyrics) {
      final candidate = await plugin.lyricsFor(track);
      if (candidate != null) {
        final legacy = await _legacyLyricsFor(
          track,
          forceRefresh: forceRefresh,
        );
        if (lyricsBeat(candidate.lyrics, legacy.document?.lyrics) ||
            legacy.kind == LyricsOutcomeKind.notFound) {
          return LyricsOutcome.found(LyricsDocument(lyrics: candidate.lyrics));
        }
        return legacy;
      }
    }
    return _legacyLyricsFor(track, forceRefresh: forceRefresh);
  }

  Future<LyricsOutcome> _legacyLyricsFor(
    Track track, {
    required bool forceRefresh,
  }) async {
    final cacheKey = _cacheKeyFor(track);
    final token = geniusToken;
    final canFetchGenius = lookupAllowed && token != null;

    if (!forceRefresh) {
      final cached = _db.lyricsCacheEntry(cacheKey);
      if (cached != null) {
        final cachedOutcome = _outcomeFromCache(cached);
        // A cache entry saved before annotation blocks existed still has its
        // annotations, but every one of them is the shape [AnnotationEntry]
        // no longer draws — plain text with a raw link sitting in it rather
        // than a picture. There is no way to fix a shape already on disk
        // without asking Genius again, so this refetches automatically,
        // exactly once per song, the same round trip "Find different lyrics
        // match" already forces by hand — nobody should have to know that
        // exists. Gated on [canFetchGenius] so that a device with lookups
        // off or no token now still gets the stale-but-real cached
        // annotations back rather than having them silently replaced with
        // an LRCLIB-only result that has none at all.
        if (!canFetchGenius || !_annotationsNeedRefresh(cachedOutcome)) {
          return cachedOutcome;
        }
        Log.debug(
          LogSubsystem.network,
          'Cached annotations predate image blocks — refetching once',
        );
      }
    }

    if (!canFetchGenius) {
      return _lyricsFromLrclibOnly(track, cacheKey);
    }

    return _lyricsWithGenius(track, cacheKey, token);
  }

  /// Whether [outcome]'s annotations were all saved before [AnnotationBlock]
  /// existed.
  ///
  /// [GeniusClient] never produces a real [GeniusAnnotation] with empty
  /// `blocks` — `_annotationFromJson` drops an entry entirely rather than
  /// keeping one with no text, so `_blocksFromText` always has at least one
  /// block to hand back. Every annotation here decoding with an empty list
  /// is therefore not "this song genuinely has nothing written about it in
  /// its notes" — it's the old cache shape, in every entry, at once.
  bool _annotationsNeedRefresh(LyricsOutcome outcome) {
    final annotations = outcome.document?.annotations ?? const [];
    return annotations.isNotEmpty &&
        annotations.every((mapped) => mapped.annotation.blocks.isEmpty);
  }

  /// The same ranked candidates [lyricsFor] would use internally, for a
  /// "find a different match" override picker. Returns an empty list when
  /// lookups are off or there is no token — there is nothing to search with.
  ///
  /// [MatchTier.weak] hits are dropped before they ever reach the picker.
  /// Genius's search is a text index rather than this app's scorer — see
  /// [matchGeniusSong]'s own doc comment — and it will hand back a "50 best
  /// albums of 2018" community ranking page alongside a real song whenever
  /// both happen to name the same artist. [useGeniusMatch]'s doc comment
  /// already trusts whatever a person actually picks regardless of tier;
  /// this only keeps confidently-wrong pages off the list they're picking
  /// from. Weak rather than [_minimumAnnotationTier]'s stricter `likely`
  /// floor, because this picker exists precisely for the borderline cases
  /// the automatic path wasn't sure enough to trust on its own — narrowing
  /// it to the same bar the automatic path already clears would leave
  /// nothing here for a person to actually choose between.
  Future<List<GeniusMatch>> searchGeniusMatches(Track track) async {
    final token = geniusToken;
    if (!lookupAllowed || token == null) return const [];

    final client = _geniusClientFactory(token);
    try {
      final matches = await matchGeniusSong(track, client);
      return [
        for (final match in matches)
          if (match.score.tier != MatchTier.weak) match,
      ];
    } on GeniusException {
      return const [];
    } finally {
      client.close();
    }
  }

  /// Re-runs the full flow pinned to [match] rather than letting a fresh
  /// search choose, and overwrites whatever was cached for [track].
  ///
  /// For the "not this song? pick another" override: [match] came from
  /// [searchGeniusMatches], so its score is trusted regardless of tier — a
  /// person choosing a specific result already did the verification a tier
  /// cutoff exists to automate.
  ///
  /// The one caller in this service that can actually return
  /// [LyricsOutcome.consentRequired]: reaching this method at all means
  /// someone is choosing a Genius match by hand, so a missing switch or
  /// token here is a real "you asked for the Genius half specifically and
  /// it isn't available" rather than the quiet LRCLIB-only fallback
  /// [lyricsFor] takes instead.
  Future<LyricsOutcome> useGeniusMatch(Track track, GeniusMatch match) async {
    final token = geniusToken;
    if (!lookupAllowed || token == null) {
      return const LyricsOutcome.consentRequired();
    }

    final cacheKey = _cacheKeyFor(track);
    final client = _geniusClientFactory(token);
    try {
      final lrclibTrack = await _fetchLrclibSafely(track);
      return await _assembleAndCache(
        cacheKey: cacheKey,
        client: client,
        match: match,
        lrclibTrack: lrclibTrack,
      );
    } finally {
      client.close();
    }
  }

  // -------------------------------------------------------------- internals

  String _cacheKeyFor(Track track) =>
      normalizeForSearch('${track.artist}|${track.title}');

  Future<LyricsOutcome> _lyricsFromLrclibOnly(
    Track track,
    String cacheKey,
  ) async {
    final lrclibTrack = await _fetchLrclibSafely(track);
    return _lyricsFromLrclibResult(cacheKey, lrclibTrack);
  }

  LyricsOutcome _lyricsFromLrclibResult(
    String cacheKey,
    LrclibTrack? lrclibTrack,
  ) {
    if (lrclibTrack == null) return const LyricsOutcome.notFound();

    final document = LyricsDocument(lyrics: _lyricsFromLrclib(lrclibTrack));
    _db.saveLyricsCacheEntry(_entryFor(cacheKey: cacheKey, document: document));
    return LyricsOutcome.found(document);
  }

  Future<LyricsOutcome> _lyricsWithGenius(
    Track track,
    String cacheKey,
    String token,
  ) async {
    final client = _geniusClientFactory(token);
    try {
      final lrclibTrack = await _fetchLrclibSafely(track);

      List<GeniusMatch> matches;
      try {
        matches = await matchGeniusSong(track, client);
      } on GeniusException {
        matches = const [];
      }

      final best = matches.isEmpty ? null : matches.first;
      // MatchTier's index runs strong(0)..weak(3), so a *higher* index is a
      // *worse* tier — this is the "at least [MatchTier.likely]" test.
      if (best == null ||
          best.score.tier.index > _minimumAnnotationTier.index) {
        return _lyricsFromLrclibResult(cacheKey, lrclibTrack);
      }

      return await _assembleAndCache(
        cacheKey: cacheKey,
        client: client,
        match: best,
        lrclibTrack: lrclibTrack,
      );
    } finally {
      client.close();
    }
  }

  Future<LyricsOutcome> _assembleAndCache({
    required String cacheKey,
    required GeniusClient client,
    required GeniusMatch match,
    required LrclibTrack? lrclibTrack,
  }) async {
    if (lrclibTrack == null) {
      // Genius verified a song LRCLIB has no words for. There is nothing to
      // show — annotations with no lyrics under them are not a lyrics view.
      return const LyricsOutcome.notFound();
    }

    var mapped = const <MappedAnnotation>[];
    try {
      final referents = await client.referents(match.hit.id);
      final lines = lrclibTrack.syncedLyrics == null
          ? const <SwayveLyricLine>[]
          : parseLrc(lrclibTrack.syncedLyrics!);
      mapped = mapAnnotations(referents, lines);
    } on GeniusException {
      // The match itself is still worth recording even when annotations
      // could not be fetched this time — a transient Genius failure should
      // not cost the lyrics LRCLIB already answered with.
    }

    // Diagnoses "the annotation shows a raw link instead of a picture"
    // without ever touching what anyone actually wrote: every field logged
    // here is a count or a fact about shape, never annotation text.
    Log.debug(
      LogSubsystem.network,
      'Annotations assembled from a fresh Genius fetch',
      data: {
        'annotations': mapped.length,
        'withBlocks': mapped
            .where((m) => m.annotation.blocks.isNotEmpty)
            .length,
        'withImageBlocks': mapped
            .where(
              (m) => m.annotation.blocks
                  .whereType<AnnotationImageBlock>()
                  .isNotEmpty,
            )
            .length,
      },
    );

    final document = LyricsDocument(
      lyrics: _lyricsFromLrclib(lrclibTrack),
      annotations: mapped,
      geniusUrl: match.hit.url?.toString(),
      matchTier: match.score.tier,
    );

    _db.saveLyricsCacheEntry(
      _entryFor(
        cacheKey: cacheKey,
        document: document,
        geniusSongId: match.hit.id,
        matchConfidence: match.score.value,
      ),
    );
    return LyricsOutcome.found(document);
  }

  /// Tries LRCLIB's exact lookup first, then its fuzzy search once that
  /// comes back with nothing.
  ///
  /// [LrclibClient.get] is a single cheap round trip and is right for most
  /// of a well-tagged, English-language library — which is why it stays
  /// first rather than being replaced. But it 404s the instant
  /// `artist_name`/`track_name`/`album_name` don't line up almost exactly
  /// with whatever string LRCLIB itself stored, and that happens far more
  /// than "LRCLIB genuinely has nothing" for a lot of real libraries: a
  /// Japanese artist tagged in kana locally against romaji on LRCLIB (or the
  /// other way round), an album LRCLIB filed as a different edition, a
  /// duration a couple of seconds off. [LrclibClient.search] is the same
  /// fuzzy index LRCLIB's own web search uses — the thing that actually
  /// found those songs in the first place — scored through
  /// [scoreLrclibHits] exactly the way a Genius hit is, and only trusted at
  /// [_minimumLrclibSearchTier] or better.
  Future<LrclibTrack?> _fetchLrclibSafely(Track track) async {
    try {
      final exact = await _lrclib.get(
        artist: track.artist,
        title: track.title,
        album: track.album,
        durationSeconds: track.duration.inSeconds == 0
            ? null
            : track.duration.inSeconds,
      );
      if (exact != null) return exact;

      final hits = await _lrclib.search(
        artist: track.artist,
        title: track.title,
      );
      final matches = scoreLrclibHits(track, hits);
      final best = matches.isEmpty ? null : matches.first;
      // Same "higher index is a worse tier" reading _lyricsWithGenius uses.
      if (best == null ||
          best.score.tier.index > _minimumLrclibSearchTier.index) {
        return null;
      }
      return best.result.asTrack;
    } on LrclibException {
      return null;
    }
  }

  SwayveLyrics _lyricsFromLrclib(LrclibTrack lrclibTrack) => SwayveLyrics(
    plain: lrclibTrack.plainLyrics,
    synced: lrclibTrack.syncedLyrics == null
        ? null
        : parseLrc(lrclibTrack.syncedLyrics!),
    source: 'LRCLIB',
  );

  LyricsOutcome _outcomeFromCache(LyricsCacheEntry entry) {
    final hasLyrics =
        (entry.plainLyrics ?? '').isNotEmpty ||
        (entry.syncedLyrics ?? '').isNotEmpty;
    if (!hasLyrics) return const LyricsOutcome.notFound();

    final lyrics = SwayveLyrics(
      plain: entry.plainLyrics,
      synced: _decodeSyncedLines(entry.syncedLyrics),
      source: entry.lyricsSource,
      explicitContent: entry.explicitContent,
    );

    final annotations = _decodeAnnotations(entry.annotations);

    // The likeliest real answer to "why is this still just a link": a cache
    // entry saved before annotation blocks existed has annotations but none
    // of them carry a block yet, and nothing re-fetches it on its own — only
    // a forced refresh (`lyricsFor(forceRefresh: true)`, or choosing a match
    // again through [useGeniusMatch]) reaches Genius again to rebuild them.
    Log.debug(
      LogSubsystem.network,
      'Lyrics served from cache',
      data: {
        'fetchedAt': entry.fetchedAt.toIso8601String(),
        'annotations': annotations.length,
        'withBlocks': annotations
            .where((m) => m.annotation.blocks.isNotEmpty)
            .length,
      },
    );

    final document = LyricsDocument(
      lyrics: lyrics,
      annotations: annotations,
      geniusUrl: entry.geniusUrl,
      matchTier: _tierFromName(entry.matchTier),
    );
    return LyricsOutcome.found(document);
  }

  LyricsCacheEntry _entryFor({
    required String cacheKey,
    required LyricsDocument document,
    String? geniusSongId,
    int? matchConfidence,
  }) => LyricsCacheEntry(
    cacheKey: cacheKey,
    geniusSongId: geniusSongId,
    geniusUrl: document.geniusUrl,
    matchTier: document.matchTier?.name,
    matchConfidence: matchConfidence,
    plainLyrics: document.lyrics.plain,
    syncedLyrics: document.lyrics.synced == null
        ? null
        : jsonEncode([
            for (final line in document.lyrics.synced!) line.toJson(),
          ]),
    annotations: document.annotations.isEmpty
        ? null
        : jsonEncode([
            for (final mapped in document.annotations)
              _annotationToJson(mapped),
          ]),
    lyricsSource: document.lyrics.source,
    explicitContent: document.lyrics.explicitContent,
    fetchedAt: DateTime.now(),
  );

  static Map<String, Object?> _annotationToJson(MappedAnnotation mapped) => {
    'lineIndex': mapped.lineIndex,
    'bodyPlain': mapped.annotation.bodyPlain,
    'votesTotal': mapped.annotation.votesTotal,
    'authorName': mapped.annotation.authorName,
    'url': mapped.annotation.url?.toString(),
    if (mapped.annotation.blocks.isNotEmpty)
      'blocks': [
        for (final block in mapped.annotation.blocks) _blockToJson(block),
      ],
  };

  static Map<String, Object?> _blockToJson(AnnotationBlock block) =>
      switch (block) {
        AnnotationTextBlock(:final text) => {'type': 'text', 'text': text},
        AnnotationImageBlock(:final url) => {
          'type': 'image',
          'url': url.toString(),
        },
      };

  static AnnotationBlock? _blockFromJson(Map<String, Object?> json) =>
      switch (json['type']) {
        'text' => switch (json['text']) {
          final String text => AnnotationTextBlock(text),
          _ => null,
        },
        'image' => switch (json['url']) {
          final String url => switch (Uri.tryParse(url)) {
            final Uri uri => AnnotationImageBlock(uri),
            null => null,
          },
          _ => null,
        },
        _ => null,
      };

  static List<SwayveLyricLine>? _decodeSyncedLines(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      return [
        for (final entry in decoded)
          if (entry is Map<String, Object?>) SwayveLyricLine.fromJson(entry),
      ];
    } catch (_) {
      return null;
    }
  }

  static List<MappedAnnotation> _decodeAnnotations(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final result = <MappedAnnotation>[];
      for (final entry in decoded) {
        if (entry is! Map<String, Object?>) continue;
        final lineIndex = entry['lineIndex'];
        final bodyPlain = entry['bodyPlain'];
        if (lineIndex is! int || bodyPlain is! String) continue;
        final rawBlocks = entry['blocks'];
        final blocks = <AnnotationBlock>[
          if (rawBlocks is List)
            for (final value in rawBlocks)
              if (value is Map<String, Object?>)
                if (_blockFromJson(value) case final AnnotationBlock block)
                  block,
        ];

        result.add(
          MappedAnnotation(
            lineIndex: lineIndex,
            annotation: GeniusAnnotation(
              bodyPlain: bodyPlain,
              blocks: blocks,
              votesTotal: (entry['votesTotal'] as num?)?.toInt() ?? 0,
              authorName: entry['authorName'] as String?,
              url: entry['url'] == null
                  ? null
                  : Uri.tryParse(entry['url'] as String),
            ),
          ),
        );
      }
      return result;
    } catch (_) {
      return const [];
    }
  }

  static MatchTier? _tierFromName(String? name) {
    if (name == null) return null;
    for (final tier in MatchTier.values) {
      if (tier.name == name) return tier;
    }
    return null;
  }
}
