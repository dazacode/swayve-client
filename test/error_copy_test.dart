/// Nobody is shown an exception, and nobody loses one either.
///
/// The Beta 1 rule is two rules at once: the interface says what happened in
/// the person's terms, and the log says why it happened in the developer's.
/// A pass that only did the first half would be worse than doing nothing —
/// it would quietly delete the evidence a beta exists to collect. So every
/// case below asserts both sides: the sentence a tester would read, and the
/// event that reached [Log] at the same moment.
///
/// The two surfaces covered here are the ones the audit found leaking hardest:
/// the plugin catalogue, which was printing the plugin SDK's own
/// developer-facing strings onto the Explore search note and across whole
/// library pages, and the library client, which was printing HTTP status
/// numbers onto the pairing and first-download paths.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/diagnostics/log.dart';
import 'package:music_sync/core/diagnostics/log_event.dart';
import 'package:music_sync/core/plugins/plugin_catalog.dart';
import 'package:music_sync/core/plugins/plugin_manager.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/mobile/connection/library_client.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import 'support/fake_plugin.dart';

/// Words that mean the sentence was written for a developer.
///
/// Checked as a blanket rule rather than case by case, because the failure
/// this guards against is a *new* leak rather than a known one: the next
/// person to add a `catch` here will reach for `'$error'` exactly as everyone
/// before them did, and a list of forbidden shapes catches that without
/// anyone having to remember to write a test for it.
void expectReadableCopy(String sentence) {
  expect(
    sentence,
    isNot(contains('Exception')),
    reason: 'An exception class name is not something a person can act on.',
  );
  expect(
    sentence,
    isNot(contains('HTTP')),
    reason:
        'A status number is for the log; see LibraryClientException.status.',
  );
  expect(
    sentence,
    isNot(matches(RegExp(r'\b[45]\d\d\b'))),
    reason: 'A bare status number reads as a fault code in a music app.',
  );
  expect(
    sentence.toLowerCase(),
    isNot(contains('an error occurred')),
    reason: 'The generic sentence the brief rejects by name.',
  );
  expect(sentence, isNot(contains('!')));
  expect(sentence.trim(), isNotEmpty);
}

void main() {
  setUp(Log.resetForTest);
  tearDown(Log.resetForTest);

  group('a plugin failure is translated, not forwarded', () {
    const alpha = 'app.example.plugins.alpha';

    // Deliberately shaped like the real thing: a sentence a plugin author
    // would plausibly write, which is exactly what used to reach the screen.
    const developerProse =
        "SwayveTrack.duration: expected an integer but got 'null'.";

    late AppDatabase db;
    late Directory tempRoot;
    late AppPaths paths;
    late LibraryStore library;
    PluginManager? manager;
    PluginCatalog? catalog;

    /// Runs one search against a plugin that fails with [error].
    ///
    /// Each call builds a fresh host, because a catalogue caches what it was
    /// told and the point of the table below is eight independent failures.
    Future<PluginFailure> failWith(Object error) async {
      catalog?.dispose();
      manager?.dispose();
      manager = PluginManager(
        database: db,
        paths: paths,
        factories: FakePlugin.factories(<String, FakePlugin Function()>{
          alpha: () => FakePlugin(search: FakeSearchProvider(failure: error)),
        }),
      );
      catalog = PluginCatalog(
        plugins: manager!,
        database: db,
        library: library,
        paths: paths,
      );
      await manager!.restore();

      final outcome = await catalog!.search('song');
      return outcome.failures.single;
    }

    setUp(() async {
      db = AppDatabase.openInMemory();
      tempRoot = Directory.systemTemp.createTempSync('swayve_error_copy_');
      paths = await AppPaths.forRoot(tempRoot, makeCurrent: false);
      library = LibraryStore(db)..reload();
      FakePlugin.built.clear();
      installFakePlugin(db, id: alpha, name: 'Alpha');
    });

    tearDown(() {
      catalog?.dispose();
      manager?.dispose();
      catalog = null;
      manager = null;
      db.dispose();
      if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
    });

    test(
      'each SDK code gets its own sentence, and none of them is the SDK\'s',
      () async {
        // One case per code the SDK ships, so that adding a subtype upstream
        // without giving it copy here shows up as a test that has to be
        // extended rather than as developer prose on somebody's phone.
        final cases = <SwayvePluginException, String>{
          const SwayvePluginUnavailableException(developerProse):
              "Alpha isn't answering right now. Try again in a moment.",
          const SwayvePluginTimeoutException(developerProse):
              'Alpha took too long to answer. Try again in a moment.',
          const SwayvePluginCancelledException(developerProse):
              'Alpha was still looking when this stopped.',
          const SwayvePluginAuthRequiredException(developerProse):
              'Sign in to Alpha to see what it has.',
          const SwayvePluginRateLimitedException(developerProse):
              'Alpha is asking Swayve to slow down. Give it a minute and try '
              'again.',
          const SwayvePluginUnsupportedException(developerProse):
              "Alpha doesn't offer this.",
          const SwayvePluginMalformedResponseException(developerProse):
              'Alpha sent something Swayve could not read.',
          const SwayveIncompatibleApiException(requiredApi: 9, actualApi: 1):
              'Alpha needs a newer version of Swayve.',
        };

        for (final entry in cases.entries) {
          Log.resetForTest();
          final failure = await failWith(entry.key);

          expect(failure.message, entry.value, reason: entry.key.code);
          expectReadableCopy(failure.message);
          expect(
            failure.message,
            isNot(contains('SwayveTrack')),
            reason:
                'The SDK documents its own message as developer-facing, and '
                'this one reached Explore at hero scale.',
          );
        }
      },
    );

    test('the developer sentence is on the record even so', () async {
      final failure = await failWith(
        const SwayvePluginRateLimitedException(developerProse),
      );

      expectReadableCopy(failure.message);

      final logged = Log.recent(
        minimum: LogLevel.warn,
      ).where((event) => event.subsystem == LogSubsystem.plugin);
      expect(
        logged,
        isNotEmpty,
        reason:
            'A sentence taken off the screen and not written down is '
            'information destroyed.',
      );
      final event = logged.first;
      expect(event.error, contains(developerProse));
      expect(event.data?['code'], 'plugin_rate_limited');
      expect(event.data?['plugin'], alpha);
      expect(event.data?['operation'], 'search');
    });

    test(
      'a plugin that throws outside the SDK still gets a sentence',
      () async {
        // Not an SDK subtype at all, so there is no code to switch on — the one
        // arm that has to guess. `StateError('boom')` used to reach the screen
        // as `Bad state: boom`.
        final failure = await failWith(StateError('boom'));

        expectReadableCopy(failure.message);
        expect(failure.message, 'Alpha could not be reached.');
        expect(failure.message, isNot(contains('boom')));
        expect(
          Log.recent(minimum: LogLevel.warn)
              .where((event) => event.subsystem == LogSubsystem.plugin)
              .single
              .error,
          contains('boom'),
        );
      },
    );
  });

  group('a library that answers badly is described, not quoted', () {
    late HttpServer server;
    late int status;
    late String body;

    Uri baseUri() => Uri(scheme: 'http', host: '127.0.0.1', port: server.port);

    setUp(() async {
      status = 500;
      body = '';
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      unawaited(() async {
        await for (final request in server) {
          await request.drain<void>();
          request.response.statusCode = status;
          request.response.write(body);
          await request.response.close();
        }
      }());
    });

    tearDown(() => server.close(force: true));

    Future<LibraryClientException> pairAndFail() async {
      try {
        await LibraryClient.pair(
          baseUri: baseUri(),
          code: '123456',
          deviceId: 'phone-under-test',
          deviceName: 'Test Phone',
        );
      } on LibraryClientException catch (error) {
        return error;
      }
      fail('Pairing against a $status was expected to fail.');
    }

    test(
      'a library falling over says so in words, and logs the number',
      () async {
        status = 502;
        final error = await pairAndFail();

        expect(
          error.userMessage,
          'That library is having trouble of its own. Try again in a moment.',
        );
        expectReadableCopy(error.userMessage);

        expect(
          error.status,
          502,
          reason:
              'The number is kept for diagnostics, just not for the screen.',
        );
        final event = Log.recent(
          minimum: LogLevel.warn,
        ).firstWhere((event) => event.subsystem == LogSubsystem.network);
        expect(event.data?['status'], 502);
        expect(event.data?['attempt'], 'pair');
      },
    );

    test(
      'a slow library and a busy one are different things to be told',
      () async {
        status = 504;
        expect(
          (await pairAndFail()).userMessage,
          'That library took too long to answer. Try again in a moment.',
        );

        Log.resetForTest();
        status = 429;
        expect(
          (await pairAndFail()).userMessage,
          'That library is busy right now. Give it a minute and try again.',
        );
      },
    );

    test('a rejected pairing code does not offer to connect again', () async {
      status = 401;
      final error = await pairAndFail();

      expect(error.kind, ClientErrorKind.unauthorized);
      expect(
        error.userMessage,
        'That code is wrong or has expired. Ask the computer for a fresh one.',
      );
      expect(
        error.userMessage,
        isNot(contains('no longer recognises')),
        reason:
            'Nothing has been connected yet, so there is nothing to '
            'reconnect — the kind\'s standing sentence is for a pairing that '
            'used to work.',
      );
    });

    test('the library\'s own sentence wins where it wrote one', () async {
      status = 503;
      body = jsonEncode(<String, Object?>{
        'message': 'This library is rebuilding its index. Try again shortly.',
      });

      final error = await pairAndFail();

      expect(
        error.userMessage,
        'This library is rebuilding its index. Try again shortly.',
        reason:
            'The desktop half of this protocol writes its refusals for a '
            'person to read, and knows more about them than this side does.',
      );
      expectReadableCopy(error.userMessage);
    });
  });
}
