@Timeout(Duration(minutes: 2))
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/audio/audio_quality.dart';
import 'package:music_sync/core/audio/sync_profile.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/sync_status.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/utils/cancellation.dart';
import 'package:music_sync/core/utils/file_hash.dart';
import 'package:music_sync/mobile/connection/library_client.dart';
import 'package:music_sync/mobile/sync/sync_engine.dart';
import 'package:music_sync/mobile/sync/sync_run.dart';
import 'package:path/path.dart' as p;

/// Stopping a sync, and picking it up again.
///
/// Both halves of this were reported from a real phone. Pressing Stop appeared
/// to do nothing, because the flag was only read between songs and the thing
/// taking the time was the song. And closing the app during a long sync looked
/// like it threw the work away, because the next launch worked out what was
/// missing from scratch and started counting again from one.
///
/// The transfers here run against a deliberately slow server. A song that
/// arrives instantly cannot be interrupted half-way through, so a test using a
/// fast one would pass whether or not any of this works.
void main() {
  late Directory sandbox;
  late AppPaths paths;
  late AppDatabase db;
  late LibraryStore library;
  late SyncEngine engine;
  late _SlowLibraryServer server;
  late LibraryClient client;

  /// Big enough that it cannot cross a loopback socket in one go.
  final audio = List<int>.generate(3 * 1024 * 1024, (i) => (i * 31) & 0xff);
  late String audioHash;

  Track trackFor(String id) => Track(
    id: id,
    hash: audioHash,
    title: 'Song $id',
    artist: 'An Artist',
    albumArtist: 'An Artist',
    album: 'An Album',
    duration: const Duration(minutes: 4),
    format: 'mp3',
    fileSize: audio.length,
    dateAdded: DateTime(2026),
    lastModified: DateTime(2026),
    spec: const AudioSpec(codec: AudioCodec.mp3, bitrate: 320000),
  );

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('musicsync_stop_');
    paths = await AppPaths.forRoot(Directory(p.join(sandbox.path, 'phone')));
    db = AppDatabase.open(paths.databaseFile);
    library = LibraryStore(db);
    engine = SyncEngine(database: db, library: library, paths: paths);

    final scratch = File(p.join(sandbox.path, 'source.bin'))
      ..writeAsBytesSync(audio);
    audioHash = await hashFile(scratch);

    server = await _SlowLibraryServer.start(audio, hash: () => audioHash);
    client = LibraryClient(baseUri: server.baseUri, token: 'test-token');
  });

  tearDown(() async {
    client.close();
    await server.stop();
    db.dispose();
    try {
      sandbox.deleteSync(recursive: true);
    } catch (_) {
      // Windows can hold the WAL open a moment longer; the directory is
      // disposable either way.
    }
  });

  test('a transfer stops part-way through rather than after the song', () async {
    final cancel = CancelSignal();
    final target = File(p.join(sandbox.path, 'partial.part'));

    final transfer = client.downloadAudio(
      trackId: 'track-1',
      target: target,
      expectedSize: audio.length,
      cancel: cancel,
      onProgress: (received, total) {
        // The first sign of movement is the moment to interrupt: any later and
        // the test would be proving that a finished download can be cancelled.
        if (received > 0 && !cancel.isCancelled) cancel.cancel();
      },
    );

    await expectLater(transfer, throwsA(isA<SyncCancelledException>()));

    final kept = target.existsSync() ? target.lengthSync() : 0;
    expect(
      kept,
      greaterThan(0),
      reason: 'what arrived before the stop has to survive it',
    );
    expect(
      kept,
      lessThan(audio.length),
      reason: 'the whole file arriving means nothing was interrupted',
    );
  });

  test(
    'the next attempt continues the file instead of starting it again',
    () async {
      final cancel = CancelSignal();
      final target = File(p.join(sandbox.path, 'resumed.part'));

      try {
        await client.downloadAudio(
          trackId: 'track-1',
          target: target,
          expectedSize: audio.length,
          cancel: cancel,
          onProgress: (received, total) {
            if (received > 0 && !cancel.isCancelled) cancel.cancel();
          },
        );
      } on SyncCancelledException {
        // Expected; the point of this test is what happens next.
      }

      final afterStop = target.lengthSync();
      server.ranges.clear();

      final outcome = await client.downloadAudio(
        trackId: 'track-1',
        target: target,
        expectedSize: audio.length,
      );

      expect(server.ranges, [
        'bytes=$afterStop-',
      ], reason: 'the second attempt has to ask for the rest, not the lot');
      expect(outcome.received, audio.length);
      expect(
        await hashFile(target),
        audioHash,
        reason: 'a resumed file that does not hash is a corrupted file',
      );
    },
  );

  test(
    'stopping writes down what is left, and does not fail the song',
    () async {
      final tracks = [for (var i = 1; i <= 3; i++) trackFor('track-$i')];
      db.upsertTracks(tracks);
      library.reload();

      engine.beginRun();
      final statuses = <SyncStatus>[];
      final run = engine.download(
        client: client,
        tracks: tracks,
        onStatus: (status) {
          statuses.add(status);
          if ((status.currentFileProgress ?? 0) > 0 && !engine.isCancelled) {
            engine.cancel();
          }
        },
      );

      final result = await run;

      expect(
        result.phase,
        SyncPhase.idle,
        reason: 'a sync someone stopped is not a sync that failed',
      );
      expect(result.failures, 0);
      expect(result.total, 3, reason: 'the run keeps its own length');

      final saved = SyncRun.load(db);
      expect(
        saved,
        isNotNull,
        reason: 'the queue is what makes resuming possible',
      );
      expect(saved!.total, 3);
      expect(saved.completed, result.completed);
      expect(saved.pending.length, 3 - result.completed);
      expect(
        saved.pending.first,
        'track-${result.completed + 1}',
        reason: 'the song that was interrupted is still first in the queue',
      );

      // The interrupted song is owed, not broken. A failed row would show a
      // warning on the sync screen for something nobody did wrong.
      final interrupted = db.trackById(saved.pending.first)!;
      expect(interrupted.syncState, SyncState.remote);
    },
  );

  test(
    'resuming carries the count forward and clears the queue when done',
    () async {
      final tracks = [for (var i = 1; i <= 2; i++) trackFor('track-$i')];
      db.upsertTracks(tracks);
      library.reload();

      // Stands in for a run that got through 5 of 7 songs before the app was
      // closed: two are left, and the count must not start again at zero.
      SyncRun(
        pending: ['track-1', 'track-2'],
        total: 7,
        completed: 5,
        profileId: SyncProfile.original.id,
      ).save(db);

      engine.beginRun();
      final statuses = <SyncStatus>[];
      final result = await engine.download(
        client: client,
        tracks: tracks,
        completedBefore: 5,
        runTotal: 7,
        onStatus: statuses.add,
      );

      expect(
        statuses.first.completed,
        5,
        reason: 'the first thing shown on resuming is where it got to',
      );
      expect(statuses.first.total, 7);
      expect(result.completed, 7);
      expect(result.phase, SyncPhase.done);
      expect(
        SyncRun.load(db),
        isNull,
        reason: 'a finished run has nothing left to resume',
      );
    },
  );

  test('a stop raised before the transfers begin is still a stop', () async {
    final tracks = [trackFor('track-1')];
    db.upsertTracks(tracks);
    library.reload();

    // The order here is the bug this guards: cancel() used to be undone by
    // download() resetting the flag on its way in, so a stop pressed while the
    // library was being checked started the whole sync anyway.
    engine.beginRun();
    engine.cancel();

    final result = await engine.download(
      client: client,
      tracks: tracks,
      onStatus: (_) {},
    );

    expect(result.completed, 0);
    expect(result.phase, SyncPhase.idle);
    expect(db.trackById('track-1')!.syncState, isNot(SyncState.downloaded));
  });
}

/// A library server that sends audio slowly enough to be interrupted.
///
/// Only the audio route is implemented, which is all the engine asks for at the
/// original quality. Range requests are honoured and recorded, because "did the
/// second attempt resume or restart" is a question only the server can answer
/// truthfully.
class _SlowLibraryServer {
  _SlowLibraryServer._(this._server, this._bytes, this._hash) {
    unawaited(_serve());
  }

  final HttpServer _server;
  final List<int> _bytes;
  final String Function() _hash;

  /// Every `range` header received, in order.
  final ranges = <String>[];

  static Future<_SlowLibraryServer> start(
    List<int> bytes, {
    required String Function() hash,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return _SlowLibraryServer._(server, bytes, hash);
  }

  Uri get baseUri => Uri(scheme: 'http', host: '127.0.0.1', port: _server.port);

  Future<void> stop() => _server.close(force: true);

  Future<void> _serve() async {
    await for (final request in _server) {
      // Deliberately not awaited, and this is the whole reason the test exists
      // in the shape it does. A stopped transfer leaves this end still writing
      // into a socket nobody is reading, and what happens then is not the same
      // on every platform: Windows fails the write almost at once, while macOS
      // simply blocks until the send buffer drains — which, with the client
      // gone, is never. Handled one at a time, that stalled write would hold up
      // the *next* request indefinitely, and the resumed download would appear
      // to hang when in fact it had never been answered.
      //
      // A real server handles requests concurrently, so this one does too.
      unawaited(
        _respond(request).catchError((Object _) {
          // The client hung up, which is precisely what a stopped transfer looks
          // like from this end.
        }),
      );
    }
  }

  Future<void> _respond(HttpRequest request) async {
    final range = request.headers.value(HttpHeaders.rangeHeader);
    if (range != null) ranges.add(range);

    var start = 0;
    if (range != null && range.startsWith('bytes=')) {
      start = int.tryParse(range.substring(6).split('-').first) ?? 0;
    }
    start = start.clamp(0, _bytes.length);

    final body = _bytes.sublist(start);
    request.response
      ..statusCode = start > 0 ? HttpStatus.partialContent : HttpStatus.ok
      ..headers.set('content-type', 'audio/mpeg')
      ..headers.set('accept-ranges', 'bytes')
      ..headers.set('x-variant-hash', _hash())
      ..headers.set('x-variant-profile', 'original')
      ..headers.contentLength = body.length;
    if (start > 0) {
      request.response.headers.set(
        'content-range',
        'bytes $start-${_bytes.length - 1}/${_bytes.length}',
      );
    }

    // Small chunks with a pause between them. Without the pause the whole file
    // crosses loopback in a single event loop turn and there is no "part-way
    // through" for a cancellation to land in.
    const chunk = 64 * 1024;
    for (var offset = 0; offset < body.length; offset += chunk) {
      final end = offset + chunk < body.length ? offset + chunk : body.length;
      request.response.add(body.sublist(offset, end));
      await request.response.flush();
      await Future<void>.delayed(const Duration(milliseconds: 12));
    }
    await request.response.close();
  }
}
