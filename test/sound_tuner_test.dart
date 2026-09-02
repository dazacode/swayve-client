import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/audio/dsp_chain.dart';
import 'package:music_sync/core/audio/equalizer.dart';
import 'package:music_sync/core/audio/output_route.dart';
import 'package:music_sync/core/audio/sound_bridge.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/player_controller.dart';
import 'package:music_sync/core/services/sound_controller.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/features/sound/sound_tuner_screen.dart';
import 'package:provider/provider.dart';

/// The listening test's one rule that cannot be checked by eye.
///
/// Everything the tuner does to the engine is temporary — it switches the
/// engine on so that a comparison is possible at all, and it auditions
/// candidates that are deliberately never written to storage. Both have to be
/// undone on every way out of the screen except "keep this". Getting it wrong
/// is invisible: the screen has gone, and the only symptom is that the music
/// sounds different afterwards for no reason anybody was given.
///
/// So the exits are tested rather than trusted.
void main() {
  late AppDatabase db;
  late SoundController sound;
  late PlayerController player;

  setUp(() async {
    db = AppDatabase.openInMemory();
    sound = SoundController(database: db, bridge: const _StubBridge());
    await sound.init();
    player = PlayerController(library: LibraryStore(db));
  });

  tearDown(() {
    player.dispose();
    // The sound controller is deliberately left alive. `endTuning` legitimately
    // outlives the widget that started it by a microtask or two — it has an
    // engine to talk to on the way out — and disposing the controller here
    // races that, which would fail these tests for a reason that has nothing to
    // do with what they are checking.
    db.dispose();
  });

  /// The tuner as the app actually presents it: pushed over something, rather
  /// than sitting at the root. The distinction is the whole point here — a root
  /// route cannot be popped, so a screen tested at the root would never be
  /// disposed and every one of these tests would pass without proving anything.
  Widget host(SoundController controller) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<SoundController>.value(value: controller),
        ChangeNotifierProvider<PlayerController>.value(value: player),
      ],
      child: MaterialApp(
        theme: AppTheme.dark(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const SoundTunerScreen(),
                  ),
                ),
                child: const Text('Open the test'),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> openTuner(
    WidgetTester tester, [
    SoundController? controller,
  ]) async {
    await tester.pumpWidget(host(controller ?? sound));
    await tester.tap(find.text('Open the test'));
    await tester.pumpAndSettle();
  }

  testWidgets('opening the test switches the engine on', (tester) async {
    expect(sound.enabled, isFalse);

    await openTuner(tester);

    // Comparing candidates against a switched-off engine would compare each of
    // them with itself.
    expect(sound.enabled, isTrue);
    expect(sound.isAuditioning, isFalse);
    expect(find.text('Start listening'), findsOneWidget);
  });

  testWidgets('closing it puts the engine back and drops the audition', (
    tester,
  ) async {
    await openTuner(tester);

    // Stands in for being part way through the comparison: something is in the
    // air that is not, and must not become, the stored setting.
    await sound.audition(const SoundChain(crossfeed: Crossfeed.natural));
    expect(sound.isAuditioning, isTrue);

    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();

    expect(sound.isAuditioning, isFalse);
    expect(sound.enabled, isFalse);
    expect(sound.storedChain, defaultChainFor(sound.activeSlot));
  });

  testWidgets('the system back button is not a way round it', (tester) async {
    await openTuner(tester);
    await sound.audition(const SoundChain(crossfeed: Crossfeed.natural));

    // What Android's back gesture and back button both arrive as.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(sound.isAuditioning, isFalse);
    expect(sound.enabled, isFalse);
  });

  testWidgets('nor is the screen being torn down under it', (tester) async {
    await openTuner(tester);
    await sound.audition(const SoundChain(curve: EqCurve.flat));

    // No pop at all — the whole tree goes. Every exit funnels through dispose
    // precisely so that the ones nobody thought of are covered too.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    expect(sound.isAuditioning, isFalse);
    expect(sound.enabled, isFalse);
  });

  testWidgets('an engine that is not there is said so, not simulated', (
    tester,
  ) async {
    final quiet = SoundController(
      database: db,
      bridge: const _StubBridge(available: false),
    );
    await quiet.init();

    await openTuner(tester, quiet);

    expect(quiet.hasEngine, isFalse);
    // No candidates to tap: three cards that all sounded identical would be a
    // comparison of nothing with nothing, dressed up as a decision.
    expect(find.text('Not on this device.'), findsOneWidget);
    expect(find.text('Start listening'), findsNothing);
    expect(find.text('A'), findsNothing);
    expect(quiet.enabled, isFalse);
  });
}

/// A platform whose engine can be present or absent on demand.
///
/// Subclassed rather than mocked because the bridge is the seam the whole
/// design rests on: everything above it is Dart, so a stub that answers
/// "available" is enough to exercise every decision this screen makes — and one
/// that answers "not available" is enough to exercise the honest alternative.
class _StubBridge extends SoundBridge {
  const _StubBridge({this.available = true});

  final bool available;

  @override
  Future<SoundEngineInfo> probe() async => available
      ? const SoundEngineInfo(
          available: true,
          name: 'Stub',
          maxBands: kEqBandCount,
          runsChain: true,
          precisionBits: 64,
          hardwareSampleRate: 48000,
        )
      : SoundEngineInfo.none;

  @override
  Future<void> setEnabled(bool enabled) async {}

  @override
  Future<void> applyChain(
    SoundChain chain, {
    required double sampleRate,
  }) async {}

  @override
  Future<double?> matchSampleRate(int hertz) async => hertz.toDouble();

  @override
  Future<OutputRoute?> currentRoute() async => const OutputRoute(
    kind: OutputKind.wired,
    name: 'Headphones',
    sampleRate: 48000,
  );

  @override
  Stream<OutputRoute> routeChanges() => const Stream<OutputRoute>.empty();
}
