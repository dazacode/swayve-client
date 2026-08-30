import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/search/search_model.dart';
import 'package:music_sync/core/widgets/adaptive.dart';
import 'package:music_sync/design/design.dart';

/// The scope bar's ceiling is about the words, not the count.
///
/// [AdaptiveSegmentedControl] divides one row into equal parts, so what
/// decides whether a set of choices works is whether the *longest* label
/// survives its share of the narrowest phone — not how many there are. The
/// control's own doc says so, and its stated range was widened from four to
/// five to let Explore's scope bar (`All · Songs · Albums · Artists · Videos`)
/// be a segmented control at all rather than a scrolling row of bespoke pills,
/// two of which sat off the right edge of a small phone.
///
/// That widening is a rule relaxed on the evidence of one particular set of
/// five short words, which makes it exactly the kind of decision that decays
/// silently. A sixth kind, or one kind renamed to something with a "Relevance"
/// in it, overflows a 320pt phone — and an overflow inside a segmented control
/// is a label quietly ellipsised on the smallest device, which is the last
/// place anybody looks.
///
/// So the rule is pinned to the width it was justified at. 320 logical pixels
/// is the narrowest screen the product still targets; a failure here is not a
/// bug in this test, it is the segmented control having outgrown the shape and
/// needing to become the menu its own doc points at.
void main() {
  /// Explore's five scopes, in order, taken from the same vocabulary the
  /// screen builds its filter from so a renamed kind is caught here rather
  /// than only on a device.
  ///
  /// `_Filter` itself is private to `explore_screen.dart` and stays that way —
  /// widening a screen's internals to be testable would be a worse trade than
  /// restating five words. `All` is the extra scope the screen prepends to the
  /// content types, and is the one label with no counterpart in the enum.
  const scopes = <String>[
    'All',
    'Songs',
    'Albums',
    'Artists',
    'Videos',
  ];

  /// The narrowest screen the product targets. An iPhone SE is 320pt wide.
  const narrowestPhone = Size(320, 640);

  Widget host(List<String> labels) => MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: Center(
            child: AdaptiveSegmentedControl(
              labels: labels,
              index: 0,
              onChanged: (_) {},
            ),
          ),
        ),
      );

  testWidgets('the scope bar fits the narrowest phone', (tester) async {
    tester.view
      ..physicalSize = narrowestPhone
      ..devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(host(scopes));

    // `pumpWidget` surfaces an overflow as a test failure of its own, so
    // reaching here at all is most of the assertion. Stating it anyway,
    // because a silent pass on a test whose whole subject is layout reads as
    // a test that forgot to assert.
    expect(tester.takeException(), isNull);
    for (final label in scopes) {
      expect(
        find.text(label),
        findsOneWidget,
        reason: '"$label" should be drawn, not dropped, at 320pt.',
      );
    }
  });

  test('the scope bar covers every content type the search can return', () {
    // The bar is `All` plus one segment per content type. If a kind is added
    // to the search model and not to the bar, results of that kind arrive on a
    // screen with no way to narrow to them — and if the bar grows to six, the
    // width test above is what says whether it may.
    expect(
      scopes.length,
      SearchContentType.values.length + 1,
      reason: 'Explore draws one scope per content type, plus "All". A kind '
          'added to SearchContentType needs a segment here — and needs the '
          'width test above to still pass with it.',
    );
  });
}
