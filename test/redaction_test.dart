import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/diagnostics/redaction.dart';

/// What a log line is allowed to say about the person running the app.
///
/// The whole premise of redacting on the way in is that the file on disk is
/// already safe, so these are not cosmetic assertions — every one of them is
/// the difference between a diagnostic export somebody can hand over and one
/// they cannot. The second half of the file is just as important as the
/// first: a redactor that ate track ids, plugin ids and error class names
/// would be safe and useless, and the tests for what must *survive* are what
/// stop the patterns from being tightened into uselessness later.
void main() {
  group('filesystem paths', () {
    test('a Windows path keeps only its filename', () {
      expect(
        redact(r'Read C:\Users\vie4e\Music\Nightdrive\halo-sun.flac'),
        'Read …/halo-sun.flac',
      );
    });

    test(
      'the home directory name never survives, even as the last segment',
      () {
        expect(redact(r'root=C:\Users\vie4e'), 'root=…/«user»');
        expect(redact('root=/Users/vie4e'), 'root=…/«user»');
        expect(redact('root=/home/vie4e'), 'root=…/«user»');
      },
    );

    test('an iOS container path keeps only its filename', () {
      expect(
        redact(
          '/var/mobile/Containers/Data/Application/'
          '9F1A-4C2B/Documents/MusicSync/library.db',
        ),
        '…/library.db',
      );
    });

    test('a path with a space in a folder still reaches the filename', () {
      expect(
        redact(r'C:\Users\vie4e\My Music\a.mp3 failed'),
        '…/a.mp3 failed',
        reason: 'Prose after the path must not be swallowed by it.',
      );
    });

    test('a UNC share is reduced the same way', () {
      expect(redact(r'\\nas\media\Music\track.flac'), '…/track.flac');
    });

    test('a relative path is left alone, because it names nobody', () {
      expect(redact('artwork/4821.img'), 'artwork/4821.img');
    });

    test('a lone slash in prose is not a path', () {
      expect(redact('Pair / rescan to fix'), 'Pair / rescan to fix');
    });
  });

  group('secrets', () {
    test('a labelled token is replaced but its label is kept', () {
      expect(
        redact('token=ghp_A1b2C3d4E5f6G7h8'),
        'token=«redacted»',
        reason: 'Knowing a token was present is half the diagnosis.',
      );
    });

    test('every labelled shape the brief names is caught', () {
      expect(redact('password: hunter2'), 'password: «redacted»');
      expect(redact('api_key=abc123def'), 'api_key=«redacted»');
      expect(redact('secret = s3cr3t'), 'secret = «redacted»');
      expect(redact('credential: abc'), 'credential: «redacted»');
      expect(
        redact('authorization: Bearer eyJhbGciOi.J9.xyz'),
        'authorization: «redacted»',
      );
    });

    test('a quoted value goes whole, not up to its first space', () {
      expect(redact('password="two words"'), 'password=«redacted»');
    });

    test('a bare bearer header is caught without a label', () {
      expect(
        redact('Authorization header was Bearer abc123def456'),
        'Authorization header was Bearer «redacted»',
      );
    });

    test('a JWT is caught on its shape alone', () {
      expect(
        redact('resp eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.dBjftJeZ4CVP'),
        'resp «redacted»',
      );
    });

    test('"Basic playback failed" is a sentence, not a credential', () {
      expect(redact('Basic playback failed'), 'Basic playback failed');
    });

    test('a map key that names a secret redacts whatever the value is', () {
      expect(
        redactMap({
          'apiKey': 'anything at all',
          'sessionToken': 42,
          'credentials': ['a', 'b'],
        }),
        {
          'apiKey': '«redacted»',
          'sessionToken': '«redacted»',
          'credentials': '«redacted»',
        },
      );
    });

    test('a secret one level down is still a secret', () {
      expect(
        redactMap({
          'request': {'url': 'https://api.example.com/v1?token=abc', 'ms': 12},
        }),
        {
          'request': {'url': 'https://«host»/v1', 'ms': 12},
        },
      );
    });
  });

  group('addresses and URLs', () {
    test('an IPv4 address goes', () {
      expect(redact('Peer 192.168.1.42 answered'), 'Peer «ip» answered');
    });

    test('an IPv6 address goes, compressed or spelled out', () {
      expect(redact('bound fe80::1'), 'bound «ip»');
      expect(
        redact('bound 2001:0db8:85a3:0000:0000:8a2e:0370:7334'),
        'bound «ip»',
      );
    });

    test('a clock is not an address', () {
      expect(
        redact('[16:32:19] timed out'),
        '[16:32:19] timed out',
        reason: 'The timestamp column is the one a reader needs most.',
      );
    });

    test('a version number is not an address', () {
      expect(redact('plugin 1.2.0 loaded'), 'plugin 1.2.0 loaded');
    });

    test('a URL loses its host and its entire query string', () {
      expect(
        redact(
          'GET https://cdn.example.com:8443/stream/4821?sig=deadbeef&e=99',
        ),
        'GET https://«host»/stream/4821',
        reason:
            'A stream signature lives in the query, and the path is the '
            'half worth keeping.',
      );
    });

    test('credentials inside a URL authority go with the host', () {
      expect(
        redact('http://admin:hunter2@10.0.0.5/library'),
        'http://«host»/library',
      );
    });

    test('a URL with no path is still host-blanked', () {
      expect(redact('probe http://192.168.1.9:8080'), 'probe http://«host»');
    });
  });

  group('what must survive', () {
    test('the facts a Swayve bug is diagnosed from are untouched', () {
      const line =
          'Playback failed track=4821 format=flac ms=1500 '
          'plugin=com.example.tidal error=SocketException';
      expect(redact(line), line);
    });

    test('numbers and booleans are not run through the text rules', () {
      expect(
        redactMap({'tracks': 1204, 'ms': 1.5, 'offline': true, 'none': null}),
        {'tracks': 1204, 'ms': 1.5, 'offline': true, 'none': null},
      );
    });

    test('an empty map costs nothing and stays empty', () {
      expect(redactMap(const {}), isEmpty);
    });
  });

  test('redaction is idempotent, so a value can pass through twice', () {
    const messy = r'C:\Users\vie4e\a.flac from 192.168.1.42 token=abc';
    final once = redact(messy);
    expect(redact(once), once);
  });
}
