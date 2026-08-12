@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/app_info.dart';
import 'package:music_sync/core/services/update_checker.dart';

void main() {
  late HttpServer stub;
  late int status;
  late String body;

  setUp(() async {
    status = 200;
    body = '{}';
    stub = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    stub.listen((request) async {
      request.response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(body);
      await request.response.close();
    });
  });

  tearDown(() => stub.close(force: true));

  UpdateChecker checkerFor() => UpdateChecker(
        endpoint: Uri(scheme: 'http', host: '127.0.0.1', port: stub.port),
      );

  String releaseJson(String tag) => jsonEncode({
        'tag_name': tag,
        'name': 'Music Sync $tag',
        'html_url': 'https://example.invalid/releases/$tag',
        'body': 'notes',
        'published_at': '2026-01-02T03:04:05Z',
      });

  test('a newer tag is reported as an available update', () async {
    body = releaseJson('v99.0.0');

    final result = await checkerFor().check();

    expect(result.outcome, UpdateOutcome.updateAvailable);
    expect(result.release!.version, 'v99.0.0');
    expect(result.release!.name, 'Music Sync v99.0.0');
    expect(result.release!.page.toString(), contains('v99.0.0'));
  });

  test('the running version is reported as up to date', () async {
    body = releaseJson('v$kAppVersion');

    final result = await checkerFor().check();

    expect(result.outcome, UpdateOutcome.upToDate);
    expect(result.release, isNotNull);
  });

  test('an older tag does not nag anyone to downgrade', () async {
    body = releaseJson('v0.0.1');

    expect((await checkerFor().check()).outcome, UpdateOutcome.upToDate);
  });

  test('404 means no releases yet, which is not a failure', () async {
    // Distinguishing this matters: telling someone the network failed when
    // nothing has been published sends them hunting a problem that isn't there.
    status = 404;
    body = '{"message":"Not Found"}';

    final result = await checkerFor().check();

    expect(result.outcome, UpdateOutcome.noReleases);
    expect(result.release, isNull);
  });

  test('a rate-limited or erroring GitHub is reported as unreachable', () async {
    status = 403;
    body = '{"message":"rate limit exceeded"}';

    expect((await checkerFor().check()).outcome, UpdateOutcome.unreachable);
  });

  test('malformed JSON is survived rather than thrown', () async {
    body = 'not json at all';

    expect((await checkerFor().check()).outcome, UpdateOutcome.unreachable);
  });

  test('a release with no tag counts as nothing published', () async {
    body = jsonEncode({'name': 'Untagged'});

    expect((await checkerFor().check()).outcome, UpdateOutcome.noReleases);
  });

  test('a dead endpoint is unreachable, not a crash', () async {
    // Port 9 is the discard port: nothing will answer.
    final dead = UpdateChecker(
      endpoint: Uri(scheme: 'http', host: '127.0.0.1', port: 9),
    );

    expect((await dead.check()).outcome, UpdateOutcome.unreachable);
  });
}
