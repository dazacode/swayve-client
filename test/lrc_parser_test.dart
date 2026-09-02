import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/lyrics/lrc_parser.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

void main() {
  group('parsing LRC text', () {
    test('reads timestamped lines in order, in hundredths of a second', () {
      const raw =
          '[00:12.50]First line\n'
          '[00:17.00]Second line\n'
          '[01:03.25]Third line\n';

      final lines = parseLrc(raw);

      expect(lines, [
        const SwayveLyricLine(
          at: Duration(seconds: 12, milliseconds: 500),
          text: 'First line',
        ),
        const SwayveLyricLine(at: Duration(seconds: 17), text: 'Second line'),
        const SwayveLyricLine(
          at: Duration(minutes: 1, seconds: 3, milliseconds: 250),
          text: 'Third line',
        ),
      ]);
    });

    test('sorts lines by time even when the source is out of order', () {
      const raw = '[00:20.00]Later\n[00:05.00]Earlier\n';
      final lines = parseLrc(raw);
      expect(lines.map((l) => l.text), ['Earlier', 'Later']);
    });

    test('keeps an empty line as an instrumental gap', () {
      const raw = '[00:05.00]\n[00:10.00]Words return\n';
      final lines = parseLrc(raw);
      expect(lines, [
        const SwayveLyricLine(at: Duration(seconds: 5), text: ''),
        const SwayveLyricLine(at: Duration(seconds: 10), text: 'Words return'),
      ]);
    });

    test('accepts a three-digit millisecond fraction', () {
      const raw = '[00:01.500]Precise\n';
      final lines = parseLrc(raw);
      expect(lines.single.at, const Duration(seconds: 1, milliseconds: 500));
    });

    test('accepts an hour component', () {
      const raw = '[1:00:00.00]An hour in\n';
      final lines = parseLrc(raw);
      expect(lines.single.at, const Duration(hours: 1));
    });

    test('skips metadata tags without throwing', () {
      const raw =
          '[ar:Some Artist]\n'
          '[ti:Some Title]\n'
          '[offset:-40]\n'
          '[00:01.00]Only real lyric\n';

      final lines = parseLrc(raw);

      expect(lines, hasLength(1));
      expect(lines.single.text, 'Only real lyric');
    });

    test('skips lines with no timestamp at all, without throwing', () {
      const raw = 'not a lyric line\n[00:01.00]Real line\ngarbage[]\n';
      expect(() => parseLrc(raw), returnsNormally);
      expect(parseLrc(raw).map((l) => l.text), ['Real line']);
    });

    test('an empty or entirely malformed block parses to an empty list', () {
      expect(parseLrc(''), isEmpty);
      expect(parseLrc('[ar:X]\n[ti:Y]\n'), isEmpty);
    });

    test(
      'a line with two timestamps produces two entries sharing the text',
      () {
        const raw = '[00:01.00][00:05.00]Double-tracked line\n';
        final lines = parseLrc(raw);
        expect(lines, [
          const SwayveLyricLine(
            at: Duration(seconds: 1),
            text: 'Double-tracked line',
          ),
          const SwayveLyricLine(
            at: Duration(seconds: 5),
            text: 'Double-tracked line',
          ),
        ]);
      },
    );
  });
}
