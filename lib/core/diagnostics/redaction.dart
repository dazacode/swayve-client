/// Taking the secrets out of a log line before it is ever written down.
///
/// ## Why this runs on the way in, not on the way out
///
/// The obvious place to sanitise a diagnostic report is at the moment somebody
/// asks for one: keep the truth on disk, redact the copy that leaves. That was
/// rejected here. This app is local-first and its log lives in the same app
/// container as the music, on a phone somebody else owns; the file is the
/// artefact most likely to be picked up by a backup, a screenshot or a support
/// conversation, and none of those go through an export path we control.
/// Redacting on the way in means the worst thing an escaped log file can hold
/// is a shape — that there *was* a token, how long a path was — rather than
/// the secret itself.
///
/// The cost of that choice is real and worth stating: redaction is lossy and
/// irreversible, so a bug that only reproduces with the exact URL is a bug we
/// have made harder to see. That trade is accepted because a leaked stream
/// signature is worse than a slower diagnosis, and because the facts that
/// actually identify a Swayve bug — track ids, plugin ids, formats, durations,
/// counts, exception class names — are deliberately *not* touched by anything
/// below.
///
/// ## What is deliberately not redacted
///
/// No general high-entropy heuristic runs here. A rule that redacted "any long
/// random-looking string" would eat every track id and every plugin id in the
/// log, which are the two things a Swayve log exists to correlate. Secrets are
/// found by the company they keep — a label that names them, an auth scheme, a
/// JWT's unmistakable three-part shape — not by how random they look.
library;

/// What a redacted value is replaced with.
///
/// Guillemets rather than `[REDACTED]` or `***` so that the substitution is
/// visibly *not* something a Swayve subsystem could have produced: no id,
/// format name or plugin id in this app contains one, so a reader never has to
/// wonder whether the marker was in the original string.
const String redactedMarker = '\u00abredacted\u00bb';

/// What a hostname inside a URL becomes.
const String hostMarker = '\u00abhost\u00bb';

/// What an IPv4 or IPv6 address becomes.
const String ipMarker = '\u00abip\u00bb';

/// What the name of a home directory becomes.
const String userMarker = '\u00abuser\u00bb';

/// Sanitises one free-text value.
///
/// Safe to call on anything, including text that has already been through
/// here: the rules are idempotent, so a value redacted twice is unchanged the
/// second time.
///
/// The order the rules run in is load-bearing, and is the reason this is one
/// function rather than a list of independent replacements:
///
/// 1. URLs are lifted out whole and stood in for by placeholders, because a
///    URL's path is the one place a run of slashes must *not* be mistaken for
///    a filesystem path. They come back at the end, host-blanked and
///    query-stripped.
/// 2. Labelled secrets (`token=…`, `password: …`) go before bare auth schemes,
///    so `authorization: Bearer eyJ…` collapses to a single marker rather than
///    two adjacent ones.
/// 3. Paths go before addresses, so a mount point that contains an IP is
///    reduced to its basename rather than half-rewritten.
String redact(String value) {
  if (value.isEmpty) return value;

  try {
    final urls = <String>[];
    var text = value.replaceAllMapped(_url, (match) {
      urls.add(_sanitiseUrl(match[0]!));
      return '\uFFFC${urls.length - 1}\uFFFC';
    });

    text = text.replaceAllMapped(
      _labelledSecret,
      (match) => '${match[1]}$redactedMarker',
    );
    text = text.replaceAllMapped(_authScheme, _redactAuthScheme);
    text = text.replaceAll(_jwt, redactedMarker);

    text = text.replaceAllMapped(_uncPath, (match) => _basename(match[0]!));
    text = text.replaceAllMapped(_windowsPath, (match) => _basename(match[0]!));
    text = text.replaceAllMapped(_posixPath, (match) => _basename(match[0]!));

    text = text.replaceAll(_ipv4, ipMarker);
    text = text.replaceAllMapped(_ipv6, _redactIpv6);

    for (var i = 0; i < urls.length; i++) {
      text = text.replaceAll('\uFFFC$i\uFFFC', urls[i]);
    }
    return text;
  } catch (_) {
    // A pattern that somehow fails on a pathological input must not be the
    // reason a log line is lost, and must not be the reason a secret is kept
    // either. Losing the value is the safe half of that choice.
    return redactedMarker;
  }
}

/// Sanitises the structured half of a log event.
///
/// Two rules, and they are different in kind. Values are run through [redact]
/// like any other text. Keys are matched by *name* — a key called `apiKey` or
/// `sessionToken` has its value replaced outright, whatever the value looks
/// like, because the caller has already told us what it is.
///
/// The name match is deliberately blunt: a substring test, so `key` catches
/// `albumKey` as well as `apiKey`. That costs the log the occasional cache key
/// it could have shown. The alternative — an allow-list of innocent key names
/// — is a list somebody has to remember to extend on the day they add the
/// field that matters, and getting that wrong writes a credential to disk.
/// Losing `albumKey=…` does not.
///
/// Nested maps and lists are walked, because `data` in this codebase carries
/// small structured facts and a secret one level down is still a secret.
Map<String, Object?> redactMap(Map<String, Object?> data) {
  if (data.isEmpty) return const <String, Object?>{};

  final result = <String, Object?>{};
  for (final entry in data.entries) {
    result[entry.key] = _isSensitiveKey(entry.key)
        ? redactedMarker
        : _redactValue(entry.value);
  }
  return result;
}

/// Key-name fragments that mean "whatever follows is a credential".
///
/// The brief's list — token, secret, password, auth, key, credential — plus
/// the four that carry the same weight in this app's own vocabulary: a
/// signature is what signs a stream URL, a cookie is a session by another
/// name, and a session id is the thing a paired computer trusts.
const List<String> _sensitiveKeyFragments = [
  'token',
  'secret',
  'password',
  'passwd',
  'auth',
  'key',
  'credential',
  'signature',
  'cookie',
  'session',
];

bool _isSensitiveKey(String key) {
  final lower = key.toLowerCase();
  for (final fragment in _sensitiveKeyFragments) {
    if (lower.contains(fragment)) return true;
  }
  return false;
}

/// Numbers and booleans pass through untouched.
///
/// They are the counts, durations and flags the log exists to carry, and
/// running them through a text sanitiser would only risk turning an innocent
/// `1.2.3.4`-shaped value into a marker for no gain — a number cannot be a
/// token.
Object? _redactValue(Object? value) {
  if (value == null) return null;
  if (value is num || value is bool) return value;
  if (value is String) return redact(value);
  if (value is Map<String, Object?>) return redactMap(value);
  if (value is Map) {
    return redactMap({
      for (final entry in value.entries) '${entry.key}': entry.value,
    });
  }
  if (value is Iterable) return [for (final item in value) _redactValue(item)];
  return redact(value.toString());
}

/// A URL, from its scheme to the first whitespace or quote.
final RegExp _url = RegExp(
  '''\\b[a-zA-Z][a-zA-Z0-9+.\\-]*://[^\\s<>"'`\\]]*''',
);

/// `label=value` or `label: value`, capturing the label so it survives.
///
/// Keeping the label is the point: `token=«redacted»` still tells a reader
/// that a token was present, which is often the whole diagnosis. The value
/// half accepts a quoted string first so that `password="two words"` does not
/// leave the second word behind, and tolerates a leading auth scheme so that
/// `authorization: Bearer …` is one substitution rather than two.
final RegExp _labelledSecret = RegExp(
  r'((?<![A-Za-z])(?:api[_\-]?key|access[_\-]?token|refresh[_\-]?token|'
  r'token|secret|password|passwd|pwd|authorization|auth|credentials?|'
  r'signature|sig|cookie|session[_\-]?id|key)\s*[:=]\s*)'
  '''(?:"[^"\\r\\n]*"|'[^'\\r\\n]*'|(?:(?:bearer|basic|digest)\\s+)?[^\\s,;"'&}\\]]+)''',
  caseSensitive: false,
);

/// A bare HTTP auth scheme and the credential after it.
final RegExp _authScheme = RegExp(
  r'\b(Bearer|Basic|Digest)\s+([A-Za-z0-9\-._~+/=]{8,})',
  caseSensitive: false,
);

/// A JSON Web Token, which is unmistakable enough to catch unlabelled.
final RegExp _jwt = RegExp(
  r'\beyJ[A-Za-z0-9_\-]{4,}\.[A-Za-z0-9_\-]+\.?[A-Za-z0-9_\-]*',
);

/// `\\server\share\folder\file`.
final RegExp _uncPath = RegExp(r'\\\\(?:[^\\/\r\n]*[\\/])+[^\\/\s]*');

/// `C:\Users\name\Music\track.flac`, and its forward-slash spelling.
///
/// Intermediate segments may contain spaces (`My Music`) because they have to
/// end in a separator to count at all; the final segment may not, so a path
/// followed by prose stops at the filename instead of swallowing the sentence.
final RegExp _windowsPath = RegExp(
  r'[A-Za-z]:[\\/](?:[^\\/\r\n]*[\\/])*[^\\/\s]+',
);

/// `/var/mobile/Containers/Data/Application/…/Documents/library.db`, and every
/// other absolute POSIX path, including the iOS container paths this app
/// actually runs from.
///
/// At least two segments are required, so a lone `/` in prose — "restart /
/// rescan" — is left alone. Two absolute paths in one sentence are read as one
/// long path and reduced to the second one's basename; that is a known and
/// accepted imprecision, because the failure mode is *less* information rather
/// than a leak.
final RegExp _posixPath = RegExp(r'(?<![\w~.\-])/(?:[^/\s][^/\r\n]*/)+[^/\s]*');

final RegExp _ipv4 = RegExp(r'\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b');

/// Candidate IPv6 addresses. Deliberately over-matching: [_redactIpv6] decides.
final RegExp _ipv6 = RegExp(
  r'(?<![0-9A-Za-z:])(?:[0-9A-Fa-f]{1,4})?'
  r'(?::(?:[0-9A-Fa-f]{1,4})?){2,7}(?![0-9A-Za-z:])',
);

/// Only a compressed (`::`) or fully spelled (seven colons) address counts.
///
/// Without this second look the pattern would eat every `16:32:19` in the
/// timestamp column, which is the most common colon-separated run in a log
/// file and the one a reader most needs.
String _redactIpv6(Match match) {
  final text = match[0]!;
  final colons = ':'.allMatches(text).length;
  if (text.contains('::') || colons == 7) return ipMarker;
  return text;
}

/// A word after `Basic` is usually a word.
///
/// "Basic playback failed" is a sentence, not a credential; a real credential
/// carries at least one character an English word does not.
String _redactAuthScheme(Match match) {
  final credential = match[2]!;
  if (!RegExp(r'[0-9\-._~+/=]').hasMatch(credential)) return match[0]!;
  return '${match[1]} $redactedMarker';
}

/// Blanks the host and drops everything after the path.
///
/// The query string goes in its entirety rather than key by key, because a
/// stream URL's signature, expiry and account id all live there and a
/// per-parameter allow-list would be one plugin away from being wrong. The
/// path stays: `/stream/track/4821` is the fact worth logging, and it is the
/// half a reader can act on. Any `user:password@` in the authority goes with
/// the host, which is the one part of this that is free.
String _sanitiseUrl(String raw) {
  final schemeEnd = raw.indexOf('://');
  if (schemeEnd < 0) return raw;

  final scheme = raw.substring(0, schemeEnd);
  var rest = raw.substring(schemeEnd + 3);

  final fragment = rest.indexOf('#');
  if (fragment >= 0) rest = rest.substring(0, fragment);
  final query = rest.indexOf('?');
  if (query >= 0) rest = rest.substring(0, query);

  final slash = rest.indexOf('/');
  final path = slash >= 0 ? rest.substring(slash) : '';

  return '$scheme://$hostMarker$path';
}

/// Reduces a path to `…/basename`.
///
/// The directories are what identify a person — a home folder is their name,
/// an iOS container is their install — and the basename is what identifies the
/// bug. Keeping only the last segment is the smallest thing that still lets
/// somebody read "the artwork file was missing" out of a log.
///
/// The one case where the basename is itself the secret is a path that stops
/// at the home directory, where the last segment *is* the account name. That
/// is recognised by its parent and replaced outright, because "the user's home
/// directory name must never survive" has no useful exception.
String _basename(String path) {
  final parts = [
    for (final part in path.split(RegExp(r'[\\/]')))
      if (part.isNotEmpty) part,
  ];
  if (parts.isEmpty) return '\u2026/';

  if (parts.length >= 2) {
    final parent = parts[parts.length - 2].toLowerCase();
    if (parent == 'users' || parent == 'home') return '\u2026/$userMarker';
  }
  return '\u2026/${parts.last}';
}
