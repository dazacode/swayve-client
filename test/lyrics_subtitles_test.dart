import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/localization/romanization_service.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/features/player/lyrics_subtitles.dart';
import 'package:provider/provider.dart';

class _LyricsEngine implements RomanizationEngine {
  int calls = 0;

  @override
  Future<String?> romanize(String text) async {
    calls++;
    return 'ni hao';
  }
}

void main() {
  testWidgets('keeps the original lyric and adds pronunciation underneath', (
    tester,
  ) async {
    final engine = _LyricsEngine();
    final service = RomanizationService(engine: engine);

    await tester.pumpWidget(
      Provider<RomanizationService>.value(
        value: service,
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: const Scaffold(
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('你好'),
                LyricsSubtitles(
                  text: '你好',
                  showPronunciation: true,
                  showTranslation: false,
                  pronunciationColor: Colors.white,
                  translationColor: Colors.grey,
                ),
              ],
            ),
          ),
        ),
      ),
    );

    // The original is painted immediately. Pronunciation is requested by the
    // child after dependencies are available and may settle on a later turn.
    expect(find.text('你好'), findsOneWidget);
    expect(find.text('ni hao'), findsNothing);

    await tester.pump();

    expect(find.text('你好'), findsOneWidget);
    expect(find.text('ni hao'), findsOneWidget);
    expect(engine.calls, 1);
  });

  testWidgets('does not request pronunciation while the option is off', (
    tester,
  ) async {
    final engine = _LyricsEngine();
    final service = RomanizationService(engine: engine);

    await tester.pumpWidget(
      Provider<RomanizationService>.value(
        value: service,
        child: const MaterialApp(
          home: Scaffold(
            body: LyricsSubtitles(
              text: '你好',
              showPronunciation: false,
              showTranslation: false,
              pronunciationColor: Colors.white,
              translationColor: Colors.grey,
            ),
          ),
        ),
      ),
    );

    expect(engine.calls, 0);
    expect(find.byType(LyricsSubtitles), findsOneWidget);
  });
}
