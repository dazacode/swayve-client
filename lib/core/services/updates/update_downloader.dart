import 'dart:async';
import 'dart:io';

import '../../app_info.dart';
import 'update_artifact.dart';

/// Thrown when a download cannot be trusted to be the file that was asked for.
class UpdateDownloadException implements Exception {
  const UpdateDownloadException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Fetches a release file to disk, reporting how far it has got.
///
/// Deliberately not the `http` package, matching [UpdateChecker]: this is a
/// large unauthenticated GET of a public file, `HttpClient` streams it without
/// holding it in memory, and using the same client for both halves of the
/// update path means one place decides what this app sends to GitHub.
///
/// Nothing here is resumable. A forty-megabyte download that fails is retried
/// from the start, which is the right trade for a thing that happens a handful
/// of times a year: range requests, partial-file bookkeeping and the "is this
/// half-file still the same release" question are all real work in exchange
/// for saving a minute on a rare failure.
class UpdateDownloader {
  const UpdateDownloader();

  static const _timeout = Duration(seconds: 30);

  /// Downloads [artifact] into [directory] and returns the finished file.
  ///
  /// [onProgress] is called with a fraction from 0 to 1 while it runs, and
  /// with null when the length is unknown — which the UI has to be able to
  /// show, because a server that omits `Content-Length` is not an error.
  Future<File> download(
    UpdateArtifact artifact, {
    required Directory directory,
    void Function(double? fraction)? onProgress,
    CancellationSignal? cancel,
  }) async {
    await directory.create(recursive: true);

    // Written under a temporary name and renamed only once it is complete, so
    // a download interrupted halfway can never be mistaken for a finished file
    // by the next launch — the rename is the commit.
    final target = File('${directory.path}${Platform.pathSeparator}${artifact.name}');
    final partial = File('${target.path}.part');
    if (await partial.exists()) await partial.delete();

    final client = HttpClient()..connectionTimeout = _timeout;
    IOSink? sink;
    try {
      final request = await client.getUrl(artifact.url).timeout(_timeout);
      request.headers.set(HttpHeaders.userAgentHeader, 'Swayve/$kAppVersion');
      final response = await request.close().timeout(_timeout);

      if (response.statusCode != 200) {
        throw UpdateDownloadException(
          'The download answered ${response.statusCode}.',
        );
      }

      // GitHub's own figure is preferred over the response's: it is what the
      // release lists, and it is what the completed file is checked against.
      final expected = artifact.size > 0
          ? artifact.size
          : (response.contentLength > 0 ? response.contentLength : 0);

      sink = partial.openWrite();
      var received = 0;
      await for (final chunk in response) {
        if (cancel?.isCancelled ?? false) {
          throw const UpdateDownloadException('Download cancelled.');
        }
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(expected > 0 ? received / expected : null);
      }
      await sink.flush();
      await sink.close();
      sink = null;

      final written = await partial.length();
      if (expected > 0 && written != expected) {
        // A truncated file is the failure mode that matters here: a half a zip
        // still unzips into something, and a half an APK still reaches the
        // installer before failing in a way nobody can read.
        throw UpdateDownloadException(
          'The download stopped early — got $written bytes of $expected.',
        );
      }

      if (await target.exists()) await target.delete();
      await partial.rename(target.path);
      onProgress?.call(1);
      return target;
    } on UpdateDownloadException {
      rethrow;
    } catch (error) {
      throw UpdateDownloadException("The download didn't finish: $error");
    } finally {
      await sink?.close();
      if (await partial.exists()) {
        try {
          await partial.delete();
        } catch (_) {
          // A leftover .part in a temp directory is not worth a second error.
        }
      }
      client.close(force: true);
    }
  }
}

/// A flag the UI can raise to stop a download in progress.
///
/// A one-field class rather than a `Completer` or a stream: the only question
/// anybody asks it is "should I stop", and the download loop asks that once
/// per chunk.
class CancellationSignal {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() => _cancelled = true;
}
