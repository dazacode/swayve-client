/// Display helpers. Anything the user reads as a number goes through here.
library;

/// Joins the parts that actually say something, and drops the ones that don't.
///
/// Every subtitle and spoken label in the app is a handful of facts run
/// together with a separator, and some of those facts are genuinely absent: a
/// service credits a track to nobody, a release names no artist. Interpolating
/// an empty one leaves the punctuation behind and nothing to punctuate —
/// `"Untitled, "`, `" · Offline"`, `Searches for "Demo" by .` — which reads as
/// a bug in the app rather than as a gap in the catalogue, and a screen reader
/// speaks the pause.
///
/// The alternative everybody reaches for first is a placeholder, and it is
/// worse: "Unknown artist" is an answer, and it is one nobody gave. Saying
/// less is the honest way to say nothing.
String joinParts(Iterable<String?> parts, {String separator = ' · '}) => parts
    .where((part) => part != null && part.trim().isNotEmpty)
    .map((part) => part!.trim())
    .join(separator);

/// `3:42`, or `1:02:11` for anything over an hour.
String formatDuration(Duration duration) {
  if (duration <= Duration.zero) return '0:00';
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60);
  final seconds = duration.inSeconds.remainder(60);
  final ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:$ss';
  }
  return '$minutes:$ss';
}

/// `48 min`, `2 hr 14 min` — for album and library totals.
String formatDurationLong(Duration duration) {
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60);
  if (hours > 0) {
    return minutes == 0 ? '$hours hr' : '$hours hr $minutes min';
  }
  if (minutes > 0) return '$minutes min';
  return '${duration.inSeconds} sec';
}

/// `4.2 MB`, `812 KB`.
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final precision = value >= 100 ? 0 : (value >= 10 ? 1 : 2);
  return '${value.toStringAsFixed(precision)} ${units[unit]}';
}

/// `1 song` / `12 songs`.
String pluralize(int count, String singular, [String? plural]) =>
    count == 1 ? '$count $singular' : '$count ${plural ?? '${singular}s'}';

/// `1,284`. Four figures is where an unseparated number stops being read as a
/// quantity and starts being read as an id.
String formatCount(int value) {
  final digits = value.abs().toString();
  final buffer = StringBuffer(value < 0 ? '-' : '');
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buffer.write(',');
    buffer.write(digits[i]);
  }
  return buffer.toString();
}

/// Human-friendly relative time: `Just now`, `12 min ago`, `Yesterday`.
String formatRelativeTime(DateTime when, {DateTime? now}) {
  final reference = now ?? DateTime.now();
  final delta = reference.difference(when);
  if (delta.inSeconds < 60) return 'Just now';
  if (delta.inMinutes < 60) return '${delta.inMinutes} min ago';
  if (delta.inHours < 24) return '${delta.inHours} hr ago';
  if (delta.inDays == 1) return 'Yesterday';
  if (delta.inDays < 7) return '${delta.inDays} days ago';
  if (delta.inDays < 30) return '${(delta.inDays / 7).floor()} weeks ago';
  return '${when.year}-${when.month.toString().padLeft(2, '0')}-'
      '${when.day.toString().padLeft(2, '0')}';
}
