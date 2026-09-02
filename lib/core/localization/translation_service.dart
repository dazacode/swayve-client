/// Asking somebody else what a song is called.
///
/// The last resort of the three layers that produce alternate names, and the
/// only one that leaves the device. A plugin's own payload is authoritative and
/// free; `transliterations` is deterministic, offline and correct within the
/// scripts it covers; this is a guess made by a machine somewhere else, and
/// everything below is arranged around that being true.
///
/// It is off until somebody switches it on, it never overwrites a name that
/// came from a better source, it never asks twice about the same title, it
/// never blocks anything a person is waiting for, and when it cannot reach the
/// internet it says nothing at all rather than putting an error in front of
/// somebody who was trying to listen to music.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../database/app_database.dart';
import '../models/alternate_names.dart';
import '../models/track.dart';
import 'search_text.dart';

/// Somewhere that can turn a title into English.
///
/// One method, and it returns null rather than throwing for every kind of
/// failure there is — no network, provider down, rate limited, nonsense
/// response. That signature is the contract that makes [TranslationService]
/// able to promise it degrades silently: there is no error to surface because
/// the interface has no way to express one, only "nothing for now".
///
/// Abstract because the choice of provider is a decision this app should be
/// able to change without anything else noticing. Today's is
/// [MyMemoryTranslationSource]; a self-hosted LibreTranslate, or a plugin that
/// wants to answer for its own catalogue, would implement this and nothing
/// above would move.
abstract class TranslationSource {
  const TranslationSource();

  /// A name for the provider, for settings copy and diagnostics. People are
  /// entitled to know who is being sent their library.
  String get name;

  /// English for [text], or null when there is none to be had right now.
  Future<String?> translate(String text);

  /// Releases whatever the implementation is holding. Called from
  /// [TranslationService.dispose].
  void close() {}
}

/// MyMemory — <https://mymemory.translated.net>.
///
/// Chosen because it is the only well-known translation API left that is
/// genuinely usable with no key and no account: a plain documented `GET`, a
/// documented anonymous quota, and a published specification rather than an
/// endpoint somebody found in a browser's network tab. That last point ruled
/// out the obvious alternative. `translate.googleapis.com/translate_a/single`
/// works today and is what most "free translation" packages actually call, and
/// it is an undocumented internal endpoint of a commercial product — using it
/// means shipping something that breaks without warning, against terms nobody
/// agreed to, in a music player. DeepL and Google Cloud both want a key and a
/// card. LibreTranslate is the right answer for anybody willing to host it, and
/// asking somebody to stand up a server before their song titles can be read is
/// not a feature.
///
/// The quota is the honest cost. Anonymous use is limited per day per address,
/// and the service says so plainly in its response rather than pretending. When
/// it runs out this returns null like any other failure, the pass stops, and it
/// picks up tomorrow — which for a fixed library is exactly the right shape,
/// since a title is translated once, ever.
class MyMemoryTranslationSource extends TranslationSource {
  MyMemoryTranslationSource({
    http.Client? client,
    this.targetLanguage = 'en',
    this.contactEmail,
  }) : _client = client ?? http.Client();

  final http.Client _client;

  /// What to translate *into*. English, because it is the language this app's
  /// interface is written in, and a person who wants something else is better
  /// served by the original than by a second machine translation of a machine
  /// translation.
  final String targetLanguage;

  /// An address the provider can reach if something goes wrong, which it asks
  /// for and rewards with a larger daily allowance. Null unless somebody has
  /// deliberately supplied one — sending an address nobody typed would be a
  /// second, quieter version of the thing this whole feature is opt-in about.
  final String? contactEmail;

  /// The provider's own ceiling on one request. Longer text is not truncated —
  /// half a title translated is a wrong title — it is simply not sent.
  static const int maxLength = 500;

  static const Duration _timeout = Duration(seconds: 8);

  @override
  String get name => 'MyMemory';

  @override
  Future<String?> translate(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || trimmed.length > maxLength) return null;

    // `Autodetect` rather than a language worked out from the script here. The
    // mapping from script to language is the part that would have made this
    // layer language-aware in exactly the way the rest of it refuses to be —
    // Cyrillic is not always Russian and Han is not always Chinese — and the
    // provider will tell us what it thinks it saw for free.
    final uri =
        Uri.https('api.mymemory.translated.net', '/get', <String, String>{
          'q': trimmed,
          'langpair': 'Autodetect|$targetLanguage',
          'mt': '1',
          'de': ?contactEmail,
        });

    try {
      final response = await _client.get(uri).timeout(_timeout);
      if (response.statusCode != 200) return null;
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<String, Object?>) return null;
      if (decoded['quotaFinished'] == true) return null;

      // Stated as an integer by the documentation and as a string by the
      // service about half the time. Compared as text so that both read the
      // same, rather than trusting a type the wire has already disagreed with.
      if ('${decoded['responseStatus']}' != '200') return null;

      final data = decoded['responseData'];
      if (data is! Map<String, Object?>) return null;
      final translated = data['translatedText'];
      if (translated is! String) return null;

      return _clean(translated, original: trimmed);
    } catch (_) {
      // Every failure lands here on purpose: a socket that never opened, a DNS
      // lookup on a train, a timeout, a body that is not JSON, a captive
      // portal's login page returned with a 200. All of them mean the same
      // thing to a person listening to music, which is nothing at all.
      return null;
    }
  }

  /// Whatever survives being read sceptically.
  ///
  /// The provider is a translation *memory* as much as a translator, so an
  /// answer can arrive carrying the segment markers a computer-aided
  /// translation tool left in it (`<bx id="1"/>`), and its error conditions
  /// arrive as shouted English in the same field a translation would have used.
  /// Both are rejected here rather than stored, because the alternative is a
  /// permanent cache entry saying a song is called
  /// `MYMEMORY WARNING: YOU USED ALL AVAILABLE FREE TRANSLATIONS FOR TODAY`.
  static String? _clean(String raw, {required String original}) {
    var text = raw.replaceAll(RegExp(r'<[^>]*>'), '').trim();
    if (text.isEmpty) return null;

    // A shouted line with no lowercase in it is this provider's error channel,
    // not a title. Real titles in caps exist, so the test is narrowed to the
    // words it actually uses.
    const complaints = <String>[
      'MYMEMORY WARNING',
      'QUOTA',
      'INVALID',
      'PLEASE SELECT',
      'NO QUERY SPECIFIED',
      'IS AN INVALID',
    ];
    final upper = text.toUpperCase();
    for (final complaint in complaints) {
      if (upper.contains(complaint)) return null;
    }

    // It handed back what it was given. Common for a title that is a proper
    // noun, and storing it would be storing the original twice under two names.
    if (normalizeForSearch(text) == normalizeForSearch(original)) return null;

    // Still not readable. A "translation" that came back in the same script
    // helps nobody who asked for this, and caching it would mean never asking
    // again.
    if (!isLatinScript(text)) return null;

    return text;
  }

  @override
  void close() => _client.close();
}

/// Fills in the names a library is missing, slowly and out of the way.
///
/// ## Off until asked
///
/// [enabled] defaults to false and is persisted through the ordinary settings
/// table under [SettingKeys.translateTitles]. This is the one piece of the
/// feature that is not a technical decision: switching it on sends the titles
/// of somebody's songs to a company they have never heard of. A library is not
/// a neutral list of facts — it is a description of a person, and the shape of
/// it says things about them that a stream of song titles arriving at a third
/// party makes legible to strangers. Nothing here infers consent from anything.
/// A title being in another script is not a request, an empty `alternates`
/// column is not a request, and the only thing that turns this on is somebody
/// finding the switch and using it.
///
/// ## Never in the way
///
/// [enrich] returns a future, and nothing a person is waiting on should ever
/// await it. It yields between every song, sleeps between requests, stops at a
/// ceiling per pass, and abandons everything the moment [cancel] is called or
/// the switch goes off. A library load, a search and a track starting all
/// happen at full speed while it is running, because none of them consults it.
class TranslationService extends ChangeNotifier {
  TranslationService({
    required AppDatabase database,
    TranslationSource? source,
    this.requestGap = const Duration(milliseconds: 1200),
    this.maxRequestsPerPass = 60,
  }) : _database = database,
       _source = source ?? MyMemoryTranslationSource() {
    _enabled = database.getBoolSetting(
      SettingKeys.translateTitles,
      fallback: false,
    );
  }

  final AppDatabase _database;
  final TranslationSource _source;

  /// How long to wait between requests.
  ///
  /// A politeness limit rather than a performance one. The provider is free and
  /// shared, this is a background job nobody is watching, and a music player
  /// that hammered a public endpoint as fast as its socket allowed would
  /// deserve the block it got. Slow is free here: a library is enriched once
  /// and then never again.
  final Duration requestGap;

  /// How many requests one call to [enrich] may make.
  ///
  /// A ceiling rather than a rate, and it exists so that pointing this at a
  /// twenty-thousand-song library does not produce a job that runs for a week
  /// and cannot be reasoned about. Each pass takes a bite; the next library
  /// load takes the next one, and the cache means nothing is ever paid for
  /// twice.
  final int maxRequestsPerPass;

  late bool _enabled;
  bool _running = false;
  int _generation = 0;
  bool _disposed = false;

  /// Whether this device may send titles to [TranslationSource].
  bool get enabled => _enabled;

  /// Whether a pass is in flight. For a settings screen that wants to say so;
  /// nothing depends on it.
  bool get running => _running;

  /// Who is being asked, for settings copy that names them.
  String get sourceName => _source.name;

  Future<void> setEnabled(bool value) async {
    if (_enabled == value) return;
    _enabled = value;
    _database.setBoolSetting(SettingKeys.translateTitles, value);
    // Switching off has to stop what is already in the air, not just prevent
    // the next pass. Somebody who changes their mind halfway through a library
    // means "stop sending my titles", and a job that finished its remaining
    // fifty requests out of politeness to itself would be ignoring them.
    if (!value) cancel();
    notifyListeners();
  }

  /// Abandons any pass in flight.
  ///
  /// A generation counter rather than a flag, so that a pass started after this
  /// call is not cancelled by it — the flag version has a race where switching
  /// off and straight back on leaves the new pass stopping itself.
  void cancel() => _generation++;

  /// One string, asked for because somebody tapped it.
  ///
  /// [enrich] is a sweep: it walks a library, holds a gap between requests and
  /// refuses to run twice at once, all of which is right for work nobody asked
  /// for and wrong for work somebody is waiting on. A tap is the opposite case
  /// — one string, wanted now, with a person watching the place it will appear
  /// — so it goes straight to the source and is deliberately not subject to
  /// [_running].
  ///
  /// Answers null when translation is off, when the text is already Latin
  /// script, or when the source declined. Null is "no translation", never an
  /// error to show: the caller is a piece of text on a screen and the worst
  /// thing it can do to somebody trying to listen to music is turn into an
  /// error message.
  ///
  /// Cached in memory for the life of the object, misses included. A name that
  /// could not be translated must not be re-requested every time it scrolls
  /// past — that is a request per row per scroll, which is how a free service
  /// stops answering. Nothing here is written to the database: this is asked
  /// about arbitrary strings, including album and artist names that have no row
  /// of their own, and [enrich] remains the only path that persists.
  Future<String?> translateOnce(String text) async {
    final trimmed = text.trim();
    if (!_enabled || _disposed || trimmed.isEmpty) return null;
    if (isLatinScript(trimmed)) return null;

    final cached = _onDemand[trimmed];
    if (cached != null) return cached.isEmpty ? null : cached;
    if (_onDemand.containsKey(trimmed)) return null;

    final answer = await _source.translate(trimmed);
    if (_disposed) return null;
    // The empty string stands in for "asked, and there is no answer", so that a
    // miss is remembered as firmly as a hit.
    _onDemand[trimmed] = answer ?? '';
    return answer;
  }

  /// Answers already held for [translateOnce], hits and misses alike.
  final Map<String, String> _onDemand = <String, String>{};

  /// Fills in what is missing for [tracks], and takes nothing away.
  ///
  /// Completes immediately and does nothing at all when [enabled] is false,
  /// which is the state this ships in — so a caller can put this on a library
  /// load unconditionally and it costs an `if`.
  ///
  /// Only ever *adds*. Every write goes through [AppDatabase.mergeAlternates],
  /// which merges in the direction [AlternateNames.mergedWith] documents: what
  /// is already stored wins every contested field, so a name a plugin's own
  /// service published survives this pass having an opinion about the same
  /// title, and this can only ever fill a hole.
  Future<void> enrich(List<Track> tracks) async {
    if (!_enabled || _disposed || tracks.isEmpty) return;
    // One pass at a time. Two overlapping passes would double the request rate
    // the gap above exists to hold down, and would spend half their requests
    // asking about the same songs.
    if (_running) return;

    _running = true;
    final generation = _generation;
    var requests = 0;
    var wrote = false;

    try {
      for (final track in tracks) {
        if (generation != _generation || _disposed) return;
        if (requests >= maxRequestsPerPass) return;

        final wanted = _gaps(track);
        if (wanted.isEmpty) continue;

        final produced = <String, String>{};
        final origins = <String, NameOrigin>{};
        for (final entry in wanted.entries) {
          if (generation != _generation || _disposed) return;
          if (requests >= maxRequestsPerPass) break;

          // Waited before the request rather than after it, so that a pass
          // which stops early has not left a debt behind it.
          if (requests > 0) await Future<void>.delayed(requestGap);
          requests++;

          final translated = await _source.translate(entry.value);
          if (translated == null) {
            // One failure is a title the provider had nothing for; several in a
            // row is the network, the quota or the service, and continuing
            // would be spending the rest of the pass discovering that
            // repeatedly. Stopping is the silent degradation this promises:
            // nothing is written, nothing is reported, and the next pass tries
            // again from wherever the cache left off.
            return;
          }
          produced[entry.key] = translated;
          origins[entry.key] = NameOrigin.translated;
        }

        if (produced.isEmpty) continue;
        _database.mergeAlternates(<String, AlternateNames>{
          track.id: AlternateNames(
            translatedTitle: produced['translatedTitle'],
            translatedArtist: produced['translatedArtist'],
            translatedAlbum: produced['translatedAlbum'],
            origins: origins,
          ),
        });
        wrote = true;
      }
    } finally {
      _running = false;
      // Only when something changed. A pass that found nothing to do — which is
      // every pass after the first over a settled library — should not be
      // rebuilding anybody's list.
      if (wrote && !_disposed) notifyListeners();
    }
  }

  /// The fields of [track] worth asking about, keyed by the
  /// [AlternateNames] field each answer belongs in.
  ///
  /// Three filters, cheapest first. A field already answered is skipped, which
  /// is what "translated once, ever" means in practice — the cache is the
  /// `alternates` column and this is the only thing that reads it as a cache.
  /// A field already in Latin letters is skipped, because asking what
  /// *Blinding Lights* means in English is a request spent to be told
  /// *Blinding Lights*. And a blank field is skipped, obviously.
  ///
  /// Romanizations are conspicuously not requested here. Those come from
  /// `transliterations`, which is a pure function of the text — deterministic,
  /// instant and offline — so storing its output would be keeping a second copy
  /// of something the app can recompute faster than it can read it back.
  Map<String, String> _gaps(Track track) {
    final stored = _database.alternatesFor(track.id);
    final wanted = <String, String>{};

    void consider(String field, String value, String? already) {
      if (already != null && already.trim().isNotEmpty) return;
      final text = value.trim();
      if (text.isEmpty) return;
      if (isLatinScript(text)) return;
      wanted[field] = text;
    }

    consider('translatedTitle', track.title, stored.translatedTitle);
    consider('translatedArtist', track.artist, stored.translatedArtist);
    consider('translatedAlbum', track.album, stored.translatedAlbum);
    return wanted;
  }

  @override
  void dispose() {
    _disposed = true;
    cancel();
    _source.close();
    super.dispose();
  }
}
