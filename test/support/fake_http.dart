/// An HTTP client that answers from a script.
///
/// The host fetches two things on a plugin's behalf — cover art, and the audio
/// of a download — and both go through `package:http`. This stands in for it so
/// those paths can be exercised without a socket: `dart test` on a machine with
/// no connection has to pass.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// One request the client was asked to make.
class RecordedRequest {
  RecordedRequest({
    required this.method,
    required this.url,
    required this.headers,
  });

  final String method;
  final Uri url;
  final Map<String, String> headers;
}

/// Answers every request with [statusCode] and [body].
///
/// Deliberately not scriptable per-URL. The tests that use it are about what
/// the *host* does with an answer — writes it to the right path, marks the row,
/// refuses to start — and a queue of scripted responses would put the shape of
/// the test in front of the behaviour it is describing.
class FakeHttpClient extends http.BaseClient {
  /// What every response carries.
  int statusCode = 200;

  /// The bytes every response carries.
  List<int> body = const <int>[];

  /// Every request made, in order.
  final List<RecordedRequest> requests = <RecordedRequest>[];

  /// Set to throw instead of answering, for the transport-failure path.
  Object? failure;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(
      RecordedRequest(
        method: request.method,
        url: request.url,
        headers: Map<String, String>.from(request.headers),
      ),
    );

    final Object? thrown = failure;
    if (thrown != null) throw thrown;

    return http.StreamedResponse(
      Stream<List<int>>.fromIterable(<List<int>>[
        if (body.isNotEmpty) body,
      ]),
      statusCode,
      contentLength: body.length,
      request: request,
      headers: <String, String>{
        'content-type': 'application/octet-stream',
        'content-length': '${body.length}',
      },
    );
  }

  /// Answers with [value] encoded as JSON.
  set json(Object? value) => body = utf8.encode(jsonEncode(value));
}
