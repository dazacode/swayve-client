import 'package:fluent_ui/fluent_ui.dart' show FluentLocalizations;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/localization/translatable_text.dart';
import 'package:music_sync/core/localization/translation_service.dart';
import 'package:provider/provider.dart';

/// Offering a translation without ever imposing one.
///
/// The behaviour worth pinning down is not that translating works — it is that
/// the original always comes back, that a Latin-script name is left completely
/// alone, and that nothing leaves the device before somebody has said it may.
void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase.openInMemory());
  tearDown(() => db.dispose());

  Widget wrap(Widget child, {required TranslationService service}) {
    return ChangeNotifierProvider<TranslationService>.value(
      value: service,
      child: MaterialApp(
        // `AppPlatform`'s convention is decided by a compile-time
        // `String.fromEnvironment`, so it cannot be overridden from a test —
        // and these run on a Windows host, where the convention is Fluent and
        // `showAdaptiveConfirm` puts up a `ContentDialog`. That dialog asserts
        // on `FluentLocalizations`, which a bare `MaterialApp` does not carry.
        //
        // The delegate rather than a `FluentApp` around everything: the widget
        // under test is the product's own and needs no Fluent scaffolding, and
        // wrapping the whole tree in a second app shell to satisfy one dialog
        // would change what is being tested. On a macOS or Linux runner this
        // line is inert.
        localizationsDelegates: const [FluentLocalizations.delegate],
        home: Scaffold(body: Center(child: child)),
      ),
    );
  }

  testWidgets('a Latin-script name gets no affordance at all', (tester) async {
    final service = TranslationService(database: db);
    addTearDown(service.dispose);

    await tester.pumpWidget(
      wrap(
        const TranslatableText(
          'Blinding Lights',
          style: TextStyle(fontSize: 16),
          translation: 'Should never be offered',
        ),
        service: service,
      ),
    );

    expect(find.text('Blinding Lights'), findsOneWidget);
    // No glyph, and — the part that matters for a list of a thousand rows —
    // no gesture detector wrapped around it either.
    expect(find.byIcon(Icons.translate_rounded), findsNothing);
    expect(find.text('Should never be offered'), findsNothing);
  });

  testWidgets('a non-Latin name is offered, swapped and put back', (
    tester,
  ) async {
    final service = TranslationService(database: db);
    addTearDown(service.dispose);

    await tester.pumpWidget(
      wrap(
        const TranslatableText(
          'ㄅㄆㄇ唱歌學注音',
          style: TextStyle(fontSize: 16),
          translation: 'Learn Zhuyin Through Song',
        ),
        service: service,
      ),
    );

    expect(find.text('ㄅㄆㄇ唱歌學注音'), findsOneWidget);
    expect(find.byIcon(Icons.translate_rounded), findsOneWidget);

    await tester.tap(find.byIcon(Icons.translate_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Learn Zhuyin Through Song'), findsOneWidget);

    // And back. The original is one tap away at every moment, which is the
    // whole difference between this and a setting that rewrites a library.
    await tester.tap(find.byIcon(Icons.translate_rounded));
    await tester.pumpAndSettle();
    expect(find.text('ㄅㄆㄇ唱歌學注音'), findsOneWidget);
  });

  testWidgets('a known translation needs no permission and no network', (
    tester,
  ) async {
    // The service is off — its default — and stays off, because a translation
    // the source already published costs nothing to show. Asking permission to
    // display a string this device is already holding would be theatre.
    final service = TranslationService(database: db, source: _RefusingSource());
    addTearDown(service.dispose);

    await tester.pumpWidget(
      wrap(
        const TranslatableText(
          '夜に駆ける',
          style: TextStyle(fontSize: 16),
          translation: 'Racing Into the Night',
        ),
        service: service,
      ),
    );

    await tester.tap(find.byIcon(Icons.translate_rounded));
    await tester.pumpAndSettle();

    expect(find.text('Racing Into the Night'), findsOneWidget);
    expect(service.enabled, isFalse);
  });

  // The consent dialog itself is deliberately not driven from a widget test.
  //
  // `showAdaptiveConfirm` picks its shell from `AppPlatform.conventions`, which
  // is decided by a compile-time `String.fromEnvironment` and so cannot be
  // pointed at Material from here. These tests run on a Windows host, where it
  // is Fluent — and a `ContentDialog` needs a `FluentTheme` *above the
  // navigator* plus the app's own theme extension inside it. Building that
  // scaffolding would mean the thing under test was no longer the thing that
  // ships.
  //
  // What the dialog is there to guarantee is tested below instead, at the level
  // where it is actually decided: nothing reaches the source while the service
  // is off, whatever the interface did or did not manage to ask.

  test('nothing is sent while translation is off', () async {
    final source = _CountingSource();
    final service = TranslationService(database: db, source: source);
    addTearDown(service.dispose);

    expect(service.enabled, isFalse, reason: 'ships off');
    expect(await service.translateOnce('おやすみがこわい'), isNull);
    expect(source.asked, isEmpty);

    // And the moment consent is given, the same call goes through — so the
    // refusal above is the switch doing its job rather than the path being
    // broken.
    await service.setEnabled(true);
    expect(await service.translateOnce('おやすみがこわい'), 'translated');
    expect(source.asked, ['おやすみがこわい']);
  });

  test('an on-demand miss is remembered, not re-asked', () async {
    final source = _CountingSource(answer: null);
    final service = TranslationService(database: db, source: source);
    addTearDown(service.dispose);
    await service.setEnabled(true);

    expect(await service.translateOnce('夜に駆ける'), isNull);
    expect(await service.translateOnce('夜に駆ける'), isNull);

    // Once. A name that could not be translated must not be re-requested every
    // time it scrolls past — that is a request per row per scroll, which is how
    // a free service stops answering.
    expect(source.asked, ['夜に駆ける']);
  });

  test('Latin script is never sent, even on demand', () async {
    final source = _CountingSource();
    final service = TranslationService(database: db, source: source);
    addTearDown(service.dispose);
    await service.setEnabled(true);

    expect(await service.translateOnce('Blinding Lights'), isNull);
    expect(source.asked, isEmpty);
  });
}

/// A source that would answer, so a test can prove it was never asked.
class _CountingSource extends TranslationSource {
  _CountingSource({this.answer = 'translated'});

  final String? answer;
  final List<String> asked = <String>[];

  @override
  String get name => 'Test';

  @override
  Future<String?> translate(String text) async {
    asked.add(text);
    return answer;
  }
}

/// A source that fails the test if it is ever reached.
class _RefusingSource extends TranslationSource {
  @override
  String get name => 'Test';

  @override
  Future<String?> translate(String text) async {
    fail('the network was reached for a translation already in hand');
  }
}
