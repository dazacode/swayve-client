import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../core/database/app_database.dart';
import '../../core/diagnostics/log.dart';
import '../../core/diagnostics/log_event.dart';
import '../../core/models/track.dart';
import '../../core/services/app_paths.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/file_hash.dart';
// Reused rather than reimplemented. Nothing in this file is desktop-specific —
// see the class comment on [PhoneImportService] for what would have to move for
// this import to stop crossing a layer boundary it has no business crossing.
import '../../desktop/scanner/metadata_extractor.dart';

/// Which part of an import is running.
///
/// Named as phases rather than folded into one bar because they are three
/// genuinely different waits with three different denominators, and somebody
/// watching a hundred files go by should be told which one they are in. The
/// alternative — a single bar over "work" — is the thing that makes a long
/// import look like a hung app: the bar crawls through copying, races through
/// tag reading, and then sits still again while covers are written, with no
/// explanation for any of it.
enum PhoneImportPhase {
  /// Reading each chosen file once, writing a copy into the app's own storage
  /// and hashing it on the way past.
  copying,

  /// Reading tags out of the files that made it.
  reading,

  /// Extracting one cover per album.
  artwork,

  /// Writing the rows and re-deriving the library. Short, and deliberately
  /// still named: it is the moment somebody is most likely to think the app
  /// stopped, because the numbers have all stopped moving.
  indexing,
}

/// Where an import has got to.
///
/// [done] and [total] are counted rather than estimated, which is the whole
/// point of publishing them. Every phase here has a real denominator — the
/// files were counted before anything was touched, and the albums were counted
/// before their covers were — so [fraction] is a measurement and never a
/// guess. A phase that could not count its own work would report a null
/// fraction and get an indeterminate line, rather than a percentage invented
/// to fill the space.
class PhoneImportProgress {
  const PhoneImportProgress({
    required this.phase,
    required this.done,
    required this.total,
    this.currentName,
  });

  final PhoneImportPhase phase;

  /// How many items of this phase's work are finished.
  final int done;

  /// How many there are in total. Zero only for a phase with nothing to do.
  final int total;

  /// The file or album being dealt with right now, as a person would recognise
  /// it — a filename, never a path. The path of a picked file on a phone is a
  /// sandbox address nobody has ever seen and cannot act on.
  final String? currentName;

  /// 0..1, or null when there is nothing to be a fraction of.
  double? get fraction => total == 0 ? null : (done / total).clamp(0.0, 1.0);
}

/// A file that did not make it, and why.
///
/// [reason] is written to be read out loud on a screen: it says what happened
/// in ordinary words and never contains an exception, an errno or a path.
/// [detail] is the other half — the actual failure, kept for a log or a
/// diagnostics export, and deliberately not shown. §10 of the design system:
/// technical detail is opt-in, and a person who has just lost one song out of
/// forty is owed a sentence rather than a stack frame.
class PhoneImportSkip {
  const PhoneImportSkip({
    required this.name,
    required this.reason,
    this.detail,
  });

  /// The filename as the person chose it.
  final String name;

  /// Plain words. Shown.
  final String reason;

  /// The underlying failure. Not shown.
  final String? detail;

  @override
  String toString() => '$name — $reason${detail == null ? '' : ' ($detail)'}';
}

/// What an import did.
///
/// Carries both halves of the answer, because they are two different questions
/// and a screen needs both. The per-run figures ([added], [alreadyHad],
/// [skipped]) describe what just happened; the library figures
/// ([librarySongs], [libraryAlbums], [libraryArtists]) describe what somebody
/// now has — which is the sentence the product actually wants to end on, and
/// which is not the same number the second time somebody imports.
class PhoneImportResult {
  const PhoneImportResult({
    required this.added,
    required this.alreadyHad,
    required this.skipped,
    required this.librarySongs,
    required this.libraryAlbums,
    required this.libraryArtists,
    required this.stopped,
  });

  /// Songs that are in the library because of this run — new rows, plus rows a
  /// paired computer had already described that this phone now holds the audio
  /// for. Both are "a song you can play that you could not play before", which
  /// is the only distinction worth making on a screen.
  final int added;

  /// Files that were already in the library, byte for byte, and were therefore
  /// left alone.
  final int alreadyHad;

  /// Everything that failed, in the order it failed.
  final List<PhoneImportSkip> skipped;

  /// The whole library, after this run.
  final int librarySongs;
  final int libraryAlbums;
  final int libraryArtists;

  /// Whether somebody stopped this part way through. Everything already
  /// brought in stayed in — this is not a rollback — so it changes what the
  /// screen says rather than what it counts.
  final bool stopped;

  bool get importedNothing => added == 0;
}

/// A way to stop an import that is already running.
///
/// A flag rather than a `Future` or a `StreamSubscription` because stopping an
/// import is not cancelling an operation — it is deciding not to start the next
/// file. Every file already copied stays copied and every row already written
/// stays written; there is nothing to unwind, and offering an "undo" that threw
/// away music somebody watched arrive would be worse than not offering to stop
/// at all.
class PhoneImportCancel {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() => _cancelled = true;
}

/// Music that is already on the phone, turned into music the app can play.
///
/// ## Why this exists
///
/// Everything else in this app arrives from somewhere: synced down from a
/// paired computer, or streamed through a plugin. Both of those assume
/// somebody has a computer running Swayve, and most people do not — so the
/// question "where's your music?" had no answer at all for a phone standing on
/// its own. This is the answer: the person points at files the phone is
/// already holding, and they become songs.
///
/// ## Why the files are copied rather than referenced
///
/// A library of references would be a library of songs that stop playing
/// tomorrow, and the reason is the picker rather than anything this app does.
/// On iOS a document picked through `UIDocumentPickerViewController` is handed
/// over as a temporary copy in the app's own container — the system is free to
/// clear it, and the security-scoped URL behind the original is not durably
/// readable once the picker has closed. Android's Storage Access Framework has
/// the same shape from the other direction: what comes back is a `content://`
/// document whose permission is scoped to the activity that asked for it, and
/// the file behind it can be moved, renamed or deleted by whatever app owns it.
///
/// So a row pointing at either address is a row that plays today and fails in a
/// week, silently, on a phone with no network to blame. Copying costs disk once
/// and buys the app's one unconditional promise: everything in the library
/// plays with everything switched off. It also means the copy participates in
/// every existing mechanism — `AppPaths.audioFile` naming, the storage figures,
/// the "remove downloads" path — instead of being a second kind of local file
/// that half the app knows about.
///
/// ## Why no OS media permission is needed
///
/// This deliberately never asks for one, on either platform. The system
/// document picker *is* the grant: it runs outside this app, and it hands back
/// exactly the files somebody chose and nothing else. Asking for the media
/// library instead would be asking for everything in order to read forty
/// things, at the first moment a stranger is deciding whether to trust this
/// app — which is the worst possible trade and the reason the picker was
/// chosen over `on_audio_query` and friends.
///
/// ## Why it is not guarded to mobile
///
/// The class is phone-shaped and lives under `lib/mobile/`, but nothing in it
/// refuses to run on a desktop, and that is on purpose: the guard belongs at
/// the door — `openImportMusic` in `lib/features/import/` checks [AppRole]
/// before it opens anything — and a service that asserted its own platform
/// could not be exercised by a test on Windows, which is where every test in
/// this repository runs.
///
/// ## What it borrows
///
/// Tags, cover art and the filename fallback are `extractMetadata`, unchanged,
/// which is the same reader the desktop scanner uses. It is the one place in
/// the app that knows how to get a title out of a file, and a second one
/// written for the phone would be a second one to keep correct. It currently
/// lives in `lib/desktop/scanner/`, which is where it was first needed rather
/// than where it belongs — it depends on nothing but `dart:io`, the tag
/// package and `lib/core/audio/`, so moving it (and `audio_spec_reader`, which
/// is already in core) to `lib/core/audio/metadata_extractor.dart` would let
/// both roles reach it without this file importing across a layer it otherwise
/// has no business touching.
class PhoneImportService {
  PhoneImportService({
    required AppDatabase database,
    required LibraryStore library,
    required AppPaths paths,
    Uuid uuid = const Uuid(),
    DateTime Function() clock = DateTime.now,
  }) : _db = database,
       _library = library,
       _paths = paths,
       _uuid = uuid,
       _clock = clock;

  final AppDatabase _db;
  final LibraryStore _library;
  final AppPaths _paths;
  final Uuid _uuid;

  /// Injected so a test can pin "added today" without sleeping. Production
  /// passes nothing and gets the wall clock.
  final DateTime Function() _clock;

  /// Brings [sources] into the library and reports what happened.
  ///
  /// Never throws for anything to do with the files themselves. One unreadable
  /// file, one format the tag reader cannot make sense of, or one write that
  /// runs out of room must not cost somebody the other thirty-nine songs they
  /// just chose — so every per-file failure becomes a [PhoneImportSkip] and the
  /// run carries on. The only way out of here without a result is a failure of
  /// the database or the library itself, which is not a thing this method can
  /// meaningfully paper over.
  Future<PhoneImportResult> importFiles(
    List<String> sources, {
    void Function(PhoneImportProgress progress)? onProgress,
    PhoneImportCancel? cancel,
  }) async {
    Log.info(
      LogSubsystem.storage,
      'Import started',
      data: {'chosen': sources.length},
    );

    final skipped = <PhoneImportSkip>[];

    // Every skip is both told and recorded, and the two say different things.
    //
    // [PhoneImportSkip.reason] is what the finished screen shows: one sentence
    // per file, written for the person who chose it. [PhoneImportSkip.detail]
    // is the real failure — an errno, a byte count, an extension — and until
    // now it was collected and then thrown away, so an import that quietly
    // dropped nine of somebody's forty songs left nothing behind to say why.
    // That is exactly the shape of beta report this whole feature has to be
    // able to answer.
    //
    // The file's own name goes in as `name` because it is the person's word
    // for the thing that failed, and it is the only way to correlate the line
    // on screen with the line in the log. The *path* deliberately does not:
    // redaction would reduce it to a basename anyway, and on both platforms
    // the path is a sandbox name that means nothing.
    void skip(PhoneImportSkip entry) {
      skipped.add(entry);
      Log.warn(
        LogSubsystem.storage,
        'Imported file skipped',
        data: {'name': entry.name, 'why': entry.detail ?? entry.reason},
      );
    }

    var alreadyHad = 0;

    // What this phone already holds, by content. Read once, up front, and kept
    // up to date as the run goes — which is what stops the same file chosen
    // twice in one selection from arriving twice.
    //
    // Plugin rows are left out. Their hashes are minted from an id rather than
    // measured over bytes, so a collision would be a coincidence rather than a
    // recognition, and adopting a streamed row into a local file would strand
    // the plugin's own handle on a song it no longer resolves.
    final knownByHash = <String, Track>{
      for (final track in _db.allTracks())
        if (!track.isPluginTrack) track.hash: track,
    };

    await _paths.audioDir.create(recursive: true);
    await _paths.tempDir.create(recursive: true);
    await _paths.artworkDir.create(recursive: true);

    // ---------------------------------------------------------------- copy
    final fresh = <_Copied>[];
    final adopted = <Track>[];

    for (var index = 0; index < sources.length; index++) {
      if (cancel?.isCancelled ?? false) break;

      final sourcePath = sources[index];
      final name = p.basename(sourcePath);
      onProgress?.call(
        PhoneImportProgress(
          phase: PhoneImportPhase.copying,
          done: index,
          total: sources.length,
          currentName: name,
        ),
      );

      if (!isSupportedAudioFile(sourcePath)) {
        skip(
          PhoneImportSkip(
            name: name,
            reason: 'Swayve cannot play this kind of file.',
            detail: 'Unsupported extension: ${p.extension(sourcePath)}',
          ),
        );
        continue;
      }

      final source = File(sourcePath);
      final format = p
          .extension(sourcePath)
          .replaceFirst('.', '')
          .toLowerCase();

      // Written under a fresh id from the start, so two files copied at the
      // same moment can never contend for one name, and named `.part` until it
      // is whole — the same arrangement the sync engine's downloads use, for
      // the same reason: a file in `audio/` is a file the rest of the app is
      // entitled to believe is complete.
      final stagedId = _uuid.v4();
      final partial = File(
        p.join(_paths.tempDir.path, '$stagedId.$format.part'),
      );

      _CopyOutcome outcome;
      try {
        outcome = await _copyAndHash(source, partial);
      } on FileSystemException catch (error) {
        await _deleteQuietly(partial);
        skip(_describeFileFailure(name, sourcePath, error));
        continue;
      } catch (error) {
        await _deleteQuietly(partial);
        skip(
          PhoneImportSkip(
            name: name,
            reason: "Swayve couldn't copy this one.",
            detail: error.toString(),
          ),
        );
        continue;
      }

      if (outcome.bytes == 0) {
        await _deleteQuietly(partial);
        skip(
          PhoneImportSkip(
            name: name,
            reason: 'This file is empty.',
            detail: '0 bytes',
          ),
        );
        continue;
      }

      final existing = knownByHash[outcome.hash];
      if (existing != null) {
        final held = existing.localPath;
        final isHeld =
            existing.syncState == SyncState.downloaded &&
            held != null &&
            File(held).existsSync();

        if (isHeld) {
          // Byte for byte the same song, already here. Left alone rather than
          // filed a second time: two rows for one recording is how a library
          // starts lying about how big it is.
          await _deleteQuietly(partial);
          alreadyHad++;
          continue;
        }

        // The library already describes this song — a paired computer listed
        // it and this phone had never downloaded it — and now this phone holds
        // the audio. Filling in the row it already has is strictly better than
        // adding a second one: the computer's tags are better than a filename,
        // the like and the play count survive, and the next sync recognises
        // the song instead of offering to fetch what is already on the disk.
        final destination = File(_paths.audioFile(existing.id, format));
        try {
          await _moveInto(partial, destination);
        } on FileSystemException catch (error) {
          await _deleteQuietly(partial);
          skip(_describeFileFailure(name, sourcePath, error));
          continue;
        }

        final filled = existing.copyWith(
          localPath: destination.path,
          syncState: SyncState.downloaded,
        );
        adopted.add(filled);
        knownByHash[outcome.hash] = filled;
        continue;
      }

      final destination = File(_paths.audioFile(stagedId, format));
      try {
        await _moveInto(partial, destination);
      } on FileSystemException catch (error) {
        await _deleteQuietly(partial);
        skip(_describeFileFailure(name, sourcePath, error));
        continue;
      }

      final copied = _Copied(
        id: stagedId,
        hash: outcome.hash,
        bytes: outcome.bytes,
        format: format,
        sourcePath: sourcePath,
        localPath: destination.path,
        modified: outcome.modified,
      );
      fresh.add(copied);
      // A placeholder row, only ever consulted through [knownByHash] for the
      // rest of this run, so that the same file chosen twice in one selection
      // is recognised the second time.
      knownByHash[outcome.hash] = _placeholderFor(copied);
    }

    onProgress?.call(
      PhoneImportProgress(
        phase: PhoneImportPhase.copying,
        done: sources.length,
        total: sources.length,
      ),
    );

    // ------------------------------------------------------------ read tags
    final now = _clock();
    final read = <_Read>[];

    for (var index = 0; index < fresh.length; index++) {
      final item = fresh[index];
      onProgress?.call(
        PhoneImportProgress(
          phase: PhoneImportPhase.reading,
          done: index,
          total: fresh.length,
          currentName: p.basename(item.sourcePath),
        ),
      );
      await _letTheScreenBreathe();

      read.add(_Read(item, _readTags(item, readArtwork: false)));
    }

    onProgress?.call(
      PhoneImportProgress(
        phase: PhoneImportPhase.reading,
        done: fresh.length,
        total: fresh.length,
      ),
    );

    // -------------------------------------------------------------- artwork
    //
    // One cover per album, and only for albums that do not already have one on
    // this phone — a second import from the same record should not re-extract
    // and re-write a picture that is sitting there.
    //
    // Done as its own pass rather than during the tag read, because a cover is
    // the one field in a tag that can be several megabytes. Reading artwork for
    // every file would hold a hundred of them in memory at once on the device
    // least able to afford it; reading it once per album, immediately writing
    // it and dropping the bytes costs one extra header parse for a handful of
    // files and never accumulates.
    final artworkByAlbum = <String, String>{};
    final representatives = <String, _Read>{};
    for (final entry in read) {
      final key = Track.albumKeyFor(entry.tags.albumArtist, entry.tags.album);
      final existing = File(_paths.artworkFile(cacheKeyFor(key)));
      if (existing.existsSync()) {
        artworkByAlbum[key] = existing.path;
        continue;
      }
      representatives.putIfAbsent(key, () => entry);
    }

    final albums = representatives.entries.toList();
    for (var index = 0; index < albums.length; index++) {
      if (cancel?.isCancelled ?? false) break;

      final (key, entry) = (albums[index].key, albums[index].value);
      onProgress?.call(
        PhoneImportProgress(
          phase: PhoneImportPhase.artwork,
          done: index,
          total: albums.length,
          currentName: entry.tags.album,
        ),
      );
      await _letTheScreenBreathe();

      final withCover = _readTags(entry.file, readArtwork: true);
      final path = await _writeArtwork(key, withCover.artwork);
      if (path != null) artworkByAlbum[key] = path;
    }

    onProgress?.call(
      PhoneImportProgress(
        phase: PhoneImportPhase.artwork,
        done: albums.length,
        total: albums.length,
      ),
    );

    // ------------------------------------------------------------- indexing
    onProgress?.call(
      const PhoneImportProgress(
        phase: PhoneImportPhase.indexing,
        done: 0,
        total: 1,
      ),
    );

    final rows = <Track>[
      ...adopted,
      for (final entry in read)
        _trackFor(
          entry,
          dateAdded: now,
          artworkPath:
              artworkByAlbum[Track.albumKeyFor(
                entry.tags.albumArtist,
                entry.tags.album,
              )],
        ),
    ];

    Log.info(
      LogSubsystem.storage,
      'Import finished',
      data: {
        'chosen': sources.length,
        'added': rows.length,
        'adopted': adopted.length,
        'skipped': skipped.length,
      },
    );

    if (rows.isNotEmpty) {
      _db.upsertTracks(rows);
      _library.reload();
    }

    onProgress?.call(
      const PhoneImportProgress(
        phase: PhoneImportPhase.indexing,
        done: 1,
        total: 1,
      ),
    );

    return PhoneImportResult(
      added: rows.length,
      alreadyHad: alreadyHad,
      skipped: skipped,
      librarySongs: _library.trackCount,
      libraryAlbums: _library.albumCount,
      // Counted off the derived list rather than by mapping `artistKey` over
      // the table, so the figure on the finished screen is the same one the
      // Artists page will show a second later. `groupIntoArtists` folds names
      // in ways a naïve key count does not.
      libraryArtists: _library.artists.length,
      stopped: cancel?.isCancelled ?? false,
    );
  }

  /// Reads tags out of the *original* file rather than the copy.
  ///
  /// The copy is named `<id>.<format>`, so a filename fallback taken from it
  /// would title every untagged song with a UUID — which is worse than
  /// "Unknown", because it looks like data rather than like an admission. The
  /// original still carries the name somebody recognises, and it is still
  /// readable: the picker's own copy survives for the life of this operation.
  ///
  /// [libraryRoot] is set to the file's own folder, which switches folder
  /// guessing off entirely. On a computer, `…/Artist/Album/01 Title.mp3` is
  /// real information and the extractor is right to use it. A picked file has
  /// no such context — on iOS it is sitting in a per-selection sandbox folder
  /// with a generated name, and on Android in a cache directory — so trusting
  /// the folder here would file somebody's music under an album called
  /// `A1B2C3D4`. Better to admit the album is unknown than to invent one.
  ExtractedMetadata _readTags(_Copied item, {required bool readArtwork}) {
    final source = File(item.sourcePath);
    try {
      return extractMetadata(
        source,
        libraryRoot: p.dirname(item.sourcePath),
        readArtwork: readArtwork,
      );
    } catch (_) {
      // `extractMetadata` documents itself as never throwing, so this is the
      // branch for a future that breaks that promise — a container the package
      // learns to parse badly, a file that vanished between two phases. The
      // song still arrives rather than being lost over its own title, named
      // after the file somebody chose.
      return ExtractedMetadata(
        title: p.basenameWithoutExtension(item.sourcePath),
        artist: 'Unknown Artist',
        albumArtist: 'Unknown Artist',
        album: 'Unknown Album',
        duration: Duration.zero,
        usedFallback: true,
      );
    }
  }

  /// Lets a frame render between two pieces of synchronous work.
  ///
  /// Reading a tag is a few milliseconds and a hundred of them in a `for` loop
  /// is one uninterrupted second of Dart with no frame in the middle — so the
  /// progress this service is publishing would be built once, at the end, and
  /// the screen it is meant to keep alive would sit still through the whole
  /// phase. The copy loop does not need this because streaming a file already
  /// yields; these two do.
  ///
  /// A zero `Future.delayed` rather than a microtask, and the difference is the
  /// point: the microtask queue drains *before* the engine draws, so awaiting a
  /// completed future would hand control back without a frame ever happening.
  Future<void> _letTheScreenBreathe() => Future<void>.delayed(Duration.zero);

  /// Builds the row for one imported file.
  ///
  /// The fields worth explaining are the ones that decide whether this is a
  /// song or a row that looks like a song:
  ///
  /// * [Track.syncState] is [SyncState.downloaded] and [Track.localPath] points
  ///   at the copy, which together are what `isPlayableOffline` reads. Anything
  ///   else here produces a row that lists, sorts and searches correctly and
  ///   then refuses to play.
  /// * [Track.sourcePath] is null. That field means "inside the watched music
  ///   folder", and there is no such folder on a phone; the picked file's own
  ///   address is a sandbox path that will not resolve again and is worth
  ///   nothing to anybody.
  /// * [Track.originDeviceId] is null, which is exactly what it means on the
  ///   computer: this device owns the file outright and no paired machine is
  ///   answerable for it. The rejected alternative was a `phone:` prefix
  ///   mirroring `Track.pluginOriginPrefix` — it would read nicely and it would
  ///   be a lie in the one place the field is load-bearing, because the orphan
  ///   sweep in `SyncEngine.mergeLibrary` scopes itself to *the device it is
  ///   talking to*, and a value that is not a paired device id is already
  ///   invisible to it. Null gets the same protection with no new vocabulary,
  ///   and `MobileController._isHiddenLibraryTrack` already answers "not
  ///   hidden" for it.
  /// * [Track.localSpec], [Track.localProfile] and [Track.localSize] stay null.
  ///   They exist to describe a copy that differs from the source — a phone
  ///   holding 192 kbps AAC of a computer's 24-bit FLAC — and this copy is the
  ///   source, byte for byte.
  Track _trackFor(
    _Read entry, {
    required DateTime dateAdded,
    required String? artworkPath,
  }) {
    final item = entry.file;
    final tags = entry.tags;

    return Track(
      id: item.id,
      hash: item.hash,
      title: tags.title,
      artist: tags.artist,
      albumArtist: tags.albumArtist,
      album: tags.album,
      trackNumber: tags.trackNumber,
      discNumber: tags.discNumber,
      year: tags.year,
      genre: tags.genre,
      duration: tags.duration,
      format: item.format,
      fileSize: item.bytes,
      localPath: item.localPath,
      artworkPath: artworkPath,
      dateAdded: dateAdded,
      lastModified: item.modified,
      syncState: SyncState.downloaded,
      spec: tags.spec,
    );
  }

  /// A stand-in for a file copied but not yet read, held only so that the same
  /// file chosen twice in one selection is recognised the second time.
  ///
  /// Never written to the database — the real row is built once its tags have
  /// been read — so everything textual on it is deliberately blank rather than
  /// guessed.
  Track _placeholderFor(_Copied item) => Track(
    id: item.id,
    hash: item.hash,
    title: '',
    artist: '',
    albumArtist: '',
    album: '',
    duration: Duration.zero,
    format: item.format,
    fileSize: item.bytes,
    localPath: item.localPath,
    dateAdded: item.modified,
    lastModified: item.modified,
    syncState: SyncState.downloaded,
  );

  /// Copies [source] to [destination] and hashes it in the same pass.
  ///
  /// One read of the file rather than two. `hashFile` next door does the same
  /// SHA-256 over its own read, and calling it before or after a copy would
  /// mean every import reads the whole selection twice — on the device with the
  /// slowest storage and a battery to worry about. The identity is needed
  /// before the copy can be kept or thrown away, so it has to be measured while
  /// the bytes are already going past.
  Future<_CopyOutcome> _copyAndHash(File source, File destination) async {
    Digest? digest;
    final hasher = sha256.startChunkedConversion(
      ChunkedConversionSink<Digest>.withCallback(
        (digests) => digest = digests.single,
      ),
    );

    final sink = destination.openWrite();
    var bytes = 0;

    try {
      await for (final chunk in source.openRead()) {
        hasher.add(chunk);
        sink.add(chunk);
        bytes += chunk.length;
      }
      hasher.close();
      await sink.flush();
      await sink.close();
    } catch (_) {
      // Closing again after a failure is what surfaces a write error that was
      // buffered rather than thrown at the call that caused it; the original
      // failure is the one worth reporting, so anything this raises is dropped.
      try {
        await sink.close();
      } catch (_) {
        // Already failing. Nothing here can improve the outcome.
      }
      rethrow;
    }

    final hash = digest;
    if (hash == null) {
      throw StateError('SHA-256 produced no digest for ${source.path}');
    }

    // Taken from the original rather than from the copy, which was written a
    // moment ago and would date every imported song to the minute it arrived.
    // "Recently added" is [Track.dateAdded]'s job; this is the file's own age.
    DateTime modified;
    try {
      modified = source.statSync().modified;
    } on FileSystemException {
      modified = _clock();
    }

    return _CopyOutcome(
      hash: hash.toString(),
      bytes: bytes,
      modified: modified,
    );
  }

  /// Puts a finished partial where the app expects to find audio.
  Future<void> _moveInto(File partial, File destination) async {
    if (destination.existsSync()) await _deleteQuietly(destination);
    await partial.rename(destination.path);
  }

  /// Writes one album's cover and returns where it went.
  ///
  /// Named by the album key exactly as the desktop scanner names it — the same
  /// `cacheKeyFor` over the same `albumKeyFor` — so a phone that later syncs
  /// the same record from a computer finds the cover already cached rather than
  /// fetching it again, and so `AppPaths.artworkFile` remains the one answer to
  /// "where is this album's picture".
  ///
  /// A failure here returns null and is not a skip. Artwork is a nicety; a song
  /// with no cover is a song, and losing one over a picture would be the wrong
  /// trade in both directions.
  Future<String?> _writeArtwork(String albumKey, List<int>? bytes) async {
    if (bytes == null || bytes.isEmpty) return null;

    final target = File(_paths.artworkFile(cacheKeyFor(albumKey)));
    if (target.existsSync()) return target.path;

    try {
      await target.writeAsBytes(bytes, flush: true);
      return target.path;
    } catch (_) {
      await _deleteQuietly(target);
      return null;
    }
  }

  /// Turns a filesystem failure into a sentence.
  ///
  /// Which side of the copy failed decides which sentence, because the two send
  /// somebody to opposite places: a file that could not be *read* is a problem
  /// with that file or with the app that owns it, and a file that could not be
  /// *written* is almost always this phone being full. `FileSystemException`
  /// carries the path of whatever it was working on, which is enough to tell
  /// them apart without inspecting an errno that differs per platform.
  PhoneImportSkip _describeFileFailure(
    String name,
    String sourcePath,
    FileSystemException error,
  ) {
    final failedOnSource = error.path == sourcePath;
    return PhoneImportSkip(
      name: name,
      reason: failedOnSource
          ? "Swayve couldn't read this file."
          : "Swayve couldn't save a copy — this phone may be out of space.",
      detail:
          '${error.message}'
          '${error.osError == null ? '' : ' (${error.osError})'}',
    );
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      if (file.existsSync()) await file.delete();
    } catch (_) {
      // A leftover file in the app's own scratch space. Nothing useful to do,
      // and nothing worth failing an import over.
    }
  }
}

/// What one pass of copy-and-hash learned.
class _CopyOutcome {
  const _CopyOutcome({
    required this.hash,
    required this.bytes,
    required this.modified,
  });

  final String hash;
  final int bytes;
  final DateTime modified;
}

/// A file that made it into the app's storage, before anything is known about
/// what is in it.
class _Copied {
  const _Copied({
    required this.id,
    required this.hash,
    required this.bytes,
    required this.format,
    required this.sourcePath,
    required this.localPath,
    required this.modified,
  });

  final String id;
  final String hash;
  final int bytes;

  /// Lowercase extension without the dot.
  final String format;

  /// Where the person's copy is. Kept for the tag read and then forgotten —
  /// see [PhoneImportService._readTags] for why the tags come from here and the
  /// audio from [localPath].
  final String sourcePath;

  final String localPath;
  final DateTime modified;
}

/// A copied file and what its tags said.
class _Read {
  const _Read(this.file, this.tags);

  final _Copied file;
  final ExtractedMetadata tags;
}
