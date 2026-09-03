@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/services/launch_update_notice.dart';
import 'package:music_sync/core/services/update_checker.dart';

/// The launch-time half of the update path.
///
/// `update_checker_test` proves the request and the parsing; this proves what
/// the app *does* with the answer, which is the half a tester can see. The
/// confetti case is the one worth having a test for at all — it fires once per
/// version, from a stored string, and "once" is exactly the kind of claim that
/// is true on the day it ships and quietly false a release later.
void main() {
  late HttpServer stub;
  late AppDatabase db;
  late String body;
  late int status;

  const running = '1.2.0-beta.5.2';

  setUp(() async {
    db = AppDatabase.openInMemory();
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

  tearDown(() async {
    db.dispose();
    await stub.close(force: true);
  });

  LaunchUpdateNotice noticeFor() => LaunchUpdateNotice(
    database: db,
    version: running,
    checker: UpdateChecker(
      endpoint: Uri(scheme: 'http', host: '127.0.0.1', port: stub.port),
    ),
  );

  String releaseJson(String tag) => jsonEncode({
    'tag_name': tag,
    'name': 'Swayve $tag',
    'html_url': 'https://example.invalid/releases/$tag',
    'body': 'notes',
    'published_at': '2026-09-02T03:04:05Z',
  });

  void allowChecking() => db.setBoolSetting(SettingKeys.checkForUpdates, true);

  test('nothing is said, and nothing is asked, until the setting is on', () async {
    // The stub would answer "you are the latest" if it were ever called. The
    // point of this test is that it is not: the promise is no request at all,
    // not a request whose answer is discarded.
    body = releaseJson('v$running');

    final announcement = await noticeFor().check();

    expect(announcement.notice, LaunchNotice.silent);
    expect(db.getSetting(SettingKeys.confirmedLatestVersion), isNull);
  });

  group('the one time it asks', () {
    test('an absent row is a question never put, not an answer', () {
      expect(noticeFor().hasNeverBeenAsked, isTrue);
    });

    test('"no" is an answer, and is never asked again', () {
      noticeFor().recordAnswer(allowed: false);

      expect(noticeFor().hasNeverBeenAsked, isFalse);
      expect(db.getBoolSetting(SettingKeys.checkForUpdates), isFalse);
    });

    test('"yes" turns the check on', () {
      noticeFor().recordAnswer(allowed: true);

      expect(noticeFor().hasNeverBeenAsked, isFalse);
      expect(db.getBoolSetting(SettingKeys.checkForUpdates), isTrue);
    });
  });

  test('being confirmed as the newest release is celebrated once', () async {
    allowChecking();
    body = releaseJson('v$running');

    final first = await noticeFor().check();
    expect(first.notice, LaunchNotice.confirmedLatest);
    expect(db.getSetting(SettingKeys.confirmedLatestVersion), running);

    // The second launch of the same build. Being up to date is the ordinary
    // state of a working install, and a burst of confetti every morning is a
    // nag rather than a celebration.
    final second = await noticeFor().check();
    expect(second.notice, LaunchNotice.silent);
  });

  test('the next version celebrates again', () async {
    allowChecking();
    db.setSetting(SettingKeys.confirmedLatestVersion, '1.2.0-beta.5.1');
    body = releaseJson('v$running');

    final announcement = await noticeFor().check();

    expect(announcement.notice, LaunchNotice.confirmedLatest);
    expect(db.getSetting(SettingKeys.confirmedLatestVersion), running);
  });

  test('a newer release is offered, and does not spend the celebration', () async {
    allowChecking();
    body = releaseJson('v1.2.0-beta.6');

    final announcement = await noticeFor().check();

    expect(announcement.notice, LaunchNotice.updateAvailable);
    expect(announcement.release!.version, 'v1.2.0-beta.6');
    // Recording it here would mean the launch *after* updating to beta.6 —
    // the one that should celebrate — found the answer already written down.
    expect(db.getSetting(SettingKeys.confirmedLatestVersion), isNull);
  });

  test('an unreachable GitHub says nothing and records nothing', () async {
    allowChecking();
    status = 500;

    final announcement = await noticeFor().check();

    expect(announcement.notice, LaunchNotice.silent);
    expect(
      db.getSetting(SettingKeys.confirmedLatestVersion),
      isNull,
      reason: 'An offline launch must not spend the one celebration this '
          'version gets, and must not report silence as good news.',
    );
  });

  test('a repository with no releases is not a confirmation', () async {
    allowChecking();
    status = 404;

    final announcement = await noticeFor().check();

    expect(announcement.notice, LaunchNotice.silent);
    expect(db.getSetting(SettingKeys.confirmedLatestVersion), isNull);
  });
}
