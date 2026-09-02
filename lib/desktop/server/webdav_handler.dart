import 'dart:io';

import 'package:shelf/shelf.dart';

import '../../core/database/app_database.dart';
import '../../core/models/track.dart';
import 'ranged_file_response.dart';

/// The username/password a WebDAV client authenticates with.
///
/// Kept apart from the pairing token: a WebDAV client speaks HTTP Basic auth,
/// not this app's bearer token, and a stranger who guesses it can only read
/// music — the pairing and invites tables are untouched by it.
typedef WebDavCredentials = ({String username, String password});

/// A read-only WebDAV Level 1 surface over the library, for general WebDAV
/// clients — Symfonium, a phone or desktop's own "connect to server" dialog,
/// `rclone` — that have no idea this app's own sync protocol exists and don't
/// need to.
///
/// Deliberately narrower than the full RFC 4918 verb set: nothing here can be
/// written to, moved or deleted, so PUT/DELETE/MKCOL/COPY/MOVE/LOCK are simply
/// absent rather than answered and refused.
class WebDavHandler {
  WebDavHandler(this._db);

  final AppDatabase _db;

  static const _davHeaders = {'dav': '1', 'ms-author-via': 'DAV'};

  Response handleOptions(Request request) => Response.ok(
    null,
    headers: {..._davHeaders, 'allow': 'OPTIONS, GET, HEAD, PROPFIND'},
  );

  /// Depth 0 answers for the resource itself; anything else — including
  /// `infinity` — answers for the resource plus its immediate children.
  /// Recursing the whole library into one response is what real WebDAV
  /// servers cap for the same reason: nobody asks for it, and the one client
  /// that did would get a multi-thousand-entry document for its trouble.
  Response handlePropfind(Request request, String rawPath) {
    final segments = _segments(rawPath);
    final node = _resolve(_buildTree(), segments);
    if (node == null) return Response.notFound(null);

    final entries = <_DavEntry>[_entryFor(segments, node)];
    if (node is _DavCollection && request.headers['depth'] != '0') {
      final names = node.children.keys.toList()..sort();
      for (final name in names) {
        entries.add(_entryFor([...segments, name], node.children[name]!));
      }
    }

    return Response(
      207,
      body: _multistatus(entries),
      headers: {
        ..._davHeaders,
        'content-type': 'application/xml; charset=utf-8',
      },
    );
  }

  Future<Response> handleGet(Request request, String rawPath) async {
    final node = _resolve(_buildTree(), _segments(rawPath));
    if (node is! _DavFile) return Response.notFound(null);

    final file = File(node.track.sourcePath!);
    if (!file.existsSync()) return Response.notFound(null);

    return rangedFileResponse(
      request,
      file,
      contentType: audioContentType(node.track.format),
    );
  }

  // ------------------------------------------------------------ the tree

  /// Built fresh per request from the index rather than cached: a library
  /// this size (hundreds to low thousands of tracks) costs nothing to walk,
  /// and a cache would need its own invalidation the moment a rescan, an
  /// edit or a like changed a row underneath it.
  _DavCollection _buildTree() {
    final root = _DavCollection('');
    for (final track in _db.allTracks()) {
      // Same filter `/api/library` applies: a plugin's song has no file on
      // this computer to serve.
      if (track.isPluginTrack || track.sourcePath == null) continue;

      final artistName = track.albumArtist.trim().isNotEmpty
          ? track.albumArtist
          : track.artist;
      final artistFolder = _folderIn(
        root,
        _sanitize(artistName, fallback: 'Unknown Artist'),
      );
      final albumFolder = _folderIn(
        artistFolder,
        _sanitize(track.album, fallback: 'Unknown Album'),
      );
      final fileName = _uniqueFileName(albumFolder, track);
      albumFolder.children[fileName] = _DavFile(fileName, track);
    }
    return root;
  }

  _DavCollection _folderIn(_DavCollection parent, String name) {
    final existing = parent.children[name];
    if (existing is _DavCollection) return existing;
    final created = _DavCollection(name);
    parent.children[name] = created;
    return created;
  }

  String _uniqueFileName(_DavCollection album, Track track) {
    final numbered = track.trackNumber != null
        ? '${track.trackNumber.toString().padLeft(2, '0')} - ${track.title}'
        : track.title;
    final base = _sanitize(numbered, fallback: track.id);

    var candidate = '$base.${track.format}';
    var suffix = 2;
    while (album.children.containsKey(candidate)) {
      candidate = '$base ($suffix).${track.format}';
      suffix++;
    }
    return candidate;
  }

  /// The same characters `_safeFilename` in `library_server.dart` strips —
  /// whatever a Windows, Android or Linux filesystem (and every WebDAV
  /// client's own path parser) would refuse.
  String _sanitize(String raw, {required String fallback}) {
    final cleaned = raw
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
        .trim();
    return cleaned.isEmpty ? fallback : cleaned;
  }

  List<String> _segments(String rawPath) => rawPath
      .split('/')
      .where((segment) => segment.isNotEmpty)
      .map(Uri.decodeComponent)
      .toList();

  _DavNode? _resolve(_DavCollection root, List<String> segments) {
    _DavNode current = root;
    for (final segment in segments) {
      if (current is! _DavCollection) return null;
      final next = current.children[segment];
      if (next == null) return null;
      current = next;
    }
    return current;
  }

  // ------------------------------------------------------------ responses

  _DavEntry _entryFor(List<String> segments, _DavNode node) {
    final isCollection = node is _DavCollection;
    return _DavEntry(
      href: _hrefFor(segments, isCollection),
      // The root has no name of its own to show — every other node is named
      // after the folder or file it is.
      displayName: segments.isEmpty ? 'Library' : node.name,
      isCollection: isCollection,
      size: node is _DavFile ? node.track.fileSize : null,
      contentType: node is _DavFile
          ? audioContentType(node.track.format)
          : null,
    );
  }

  String _hrefFor(List<String> segments, bool isCollection) {
    final encoded = segments.map(Uri.encodeComponent).join('/');
    final base = encoded.isEmpty ? '/dav/' : '/dav/$encoded';
    return isCollection && !base.endsWith('/') ? '$base/' : base;
  }

  String _multistatus(List<_DavEntry> entries) {
    final buffer = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="utf-8"?>')
      ..writeln('<D:multistatus xmlns:D="DAV:">');
    for (final entry in entries) {
      buffer
        ..writeln('<D:response>')
        ..writeln('<D:href>${_xmlEscape(entry.href)}</D:href>')
        ..writeln('<D:propstat><D:prop>')
        ..writeln(
          '<D:displayname>${_xmlEscape(entry.displayName)}</D:displayname>',
        );
      if (entry.isCollection) {
        buffer.writeln('<D:resourcetype><D:collection/></D:resourcetype>');
      } else {
        buffer
          ..writeln('<D:resourcetype/>')
          ..writeln('<D:getcontentlength>${entry.size}</D:getcontentlength>')
          ..writeln(
            '<D:getcontenttype>${_xmlEscape(entry.contentType!)}</D:getcontenttype>',
          );
      }
      buffer.writeln(
        '</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>'
        '</D:response>',
      );
    }
    buffer.writeln('</D:multistatus>');
    return buffer.toString();
  }

  String _xmlEscape(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');
}

sealed class _DavNode {
  const _DavNode(this.name);
  final String name;
}

class _DavFile extends _DavNode {
  const _DavFile(super.name, this.track);
  final Track track;
}

class _DavCollection extends _DavNode {
  _DavCollection(super.name);
  final Map<String, _DavNode> children = {};
}

class _DavEntry {
  const _DavEntry({
    required this.href,
    required this.displayName,
    required this.isCollection,
    this.size,
    this.contentType,
  });

  final String href;
  final String displayName;
  final bool isCollection;
  final int? size;
  final String? contentType;
}
