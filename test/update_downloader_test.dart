@Timeout(Duration(minutes: 2))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/services/update_checker.dart';
import 'package:music_sync/core/services/updates/update_artifact.dart';
import 'package:music_sync/core/services/updates/update_downloader.dart';

/// Fetching a release file, and refusing one that arrived wrong.
///
/// The truncation case is the reason this has tests at all. A download that
/// stops at ninety per cent leaves a file that still *exists*, still unzips
/// into something, and still reaches the Android installer before failing in
/// language nobody can read — so the length check is the difference between
/// "the download failed, try again" and an unexplained broken install.
void main() {
  late HttpServer stub;
  late Directory scratch;
  late List<int> payload;
  late int declaredLength;
  late int status;

  setUp(() async {
    payload = List<int>.generate(64 * 1024, (i) => i % 256);
    declaredLength = payload.length;
    status = 200;
    scratch = await Directory.systemTemp.createTemp('swayve-update-test');

    stub = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    stub.listen((request) async {
      if (status != 200) {
        request.response.statusCode = status;
        await request.response.close();
        return;
      }
      request.response
        ..statusCode = 200
        ..contentLength = declaredLength
        ..add(payload);
      await request.response.close();
    });
  });

  tearDown(() async {
    await stub.close(force: true);
    if (scratch.existsSync()) scratch.deleteSync(recursive: true);
  });

  UpdateArtifact artifact({String name = 'Swayve-test-windows.zip', int? size}) {
    return UpdateArtifact(
      asset: ReleaseAsset(
        name: name,
        url: Uri(scheme: 'http', host: '127.0.0.1', port: stub.port, path: '/$name'),
        size: size ?? payload.length,
      ),
      kind: InstallKind.windowsFolder,
    );
  }

  test('it writes the file and reports its way there', () async {
    final seen = <double?>[];

    final file = await const UpdateDownloader().download(
      artifact(),
      directory: scratch,
      onProgress: seen.add,
    );

    expect(file.existsSync(), isTrue);
    expect(file.lengthSync(), payload.length);
    expect(file.path, endsWith('Swayve-test-windows.zip'));
    expect(seen, isNotEmpty);
    expect(seen.last, 1);
  });

  test('nothing is left behind under the temporary name', () async {
    await const UpdateDownloader().download(artifact(), directory: scratch);

    final leftovers = scratch
        .listSync()
        .where((entry) => entry.path.endsWith('.part'))
        .toList();
    expect(leftovers, isEmpty);
  });

  test('a short download is refused rather than kept', () async {
    // GitHub said the file is twice the size the server actually sends, which
    // is exactly the shape of a connection dropping mid-transfer.
    final short = artifact(size: payload.length * 2);

    await expectLater(
      const UpdateDownloader().download(short, directory: scratch),
      throwsA(isA<UpdateDownloadException>()),
    );

    expect(
      scratch.listSync(),
      isEmpty,
      reason: 'A refused download must not leave a file anything could pick up.',
    );
  });

  test('a cancelled download stops and leaves nothing', () async {
    final signal = CancellationSignal()..cancel();

    await expectLater(
      const UpdateDownloader().download(
        artifact(),
        directory: scratch,
        cancel: signal,
      ),
      throwsA(isA<UpdateDownloadException>()),
    );

    expect(scratch.listSync(), isEmpty);
  });

  test('an error status is a failure, not an empty file', () async {
    // An asset that has been renamed, or a release deleted between the check
    // and the download. The file must not exist afterwards.
    status = 404;

    await expectLater(
      const UpdateDownloader().download(artifact(), directory: scratch),
      throwsA(
        isA<UpdateDownloadException>().having(
          (error) => error.message,
          'message',
          contains('404'),
        ),
      ),
    );

    expect(scratch.listSync(), isEmpty);
  });
}
