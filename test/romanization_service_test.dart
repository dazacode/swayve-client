import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/localization/romanization_service.dart';

class _FakeRomanizationEngine implements RomanizationEngine {
  _FakeRomanizationEngine(this.answer);

  final String? answer;
  int calls = 0;

  @override
  Future<String?> romanize(String text) async {
    calls++;
    return answer;
  }
}

void main() {
  group('RomanizationService', () {
    test('does no work for Latin text', () async {
      final engine = _FakeRomanizationEngine('ignored');
      final service = RomanizationService(engine: engine);

      expect(await service.romanizeOnce('Blinding Lights'), isNull);
      expect(engine.calls, 0);
    });

    test('caches hits and misses', () async {
      final engine = _FakeRomanizationEngine('annyeong');
      final service = RomanizationService(engine: engine);

      expect(await service.romanizeOnce('안녕'), 'annyeong');
      expect(await service.romanizeOnce('안녕'), 'annyeong');
      expect(engine.calls, 1);

      final missEngine = _FakeRomanizationEngine(null);
      final missService = RomanizationService(engine: missEngine);
      expect(await missService.romanizeOnce('夜に駆ける'), isNull);
      expect(await missService.romanizeOnce('夜に駆ける'), isNull);
      expect(missEngine.calls, 1);
    });

    test('deduplicates concurrent requests', () async {
      final engine = _FakeRomanizationEngine('sakura');
      final service = RomanizationService(engine: engine);

      final results = await Future.wait([
        service.romanizeOnce('さくら'),
        service.romanizeOnce('さくら'),
      ]);

      expect(results, ['sakura', 'sakura']);
      expect(engine.calls, 1);
    });

    test('default engine uses phrase-aware pinyin for Chinese', () async {
      const engine = DefaultRomanizationEngine();

      expect(await engine.romanize('重复的重量'), 'chong fu de zhong liang');
    });

    test(
      'default engine keeps Japanese kanji from becoming Chinese pinyin',
      () async {
        const engine = DefaultRomanizationEngine();

        expect(await engine.romanize('夜に駆ける'), isNull);
      },
    );
  });
}
