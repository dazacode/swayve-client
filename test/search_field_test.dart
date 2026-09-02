import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/widgets/app_input.dart';
import 'package:music_sync/design/design.dart';

/// The search control's shape, and the one bug it keeps growing back.
///
/// `InputDecorationTheme` gives every field in the app an outline and a fill,
/// and it supplies them as `enabledBorder`/`focusedBorder` — which beat a
/// field's own `border: InputBorder.none` in exactly the states a field is
/// usually in. A control that draws its own container therefore drew the
/// theme's a second time inside it: a box in a box, with the clear button
/// stranded outside the inner one.
///
/// The look itself is platform-specific and cannot be pumped on the machine
/// the tests run on — `AppPlatform.conventions` reads the real OS. What is
/// asserted here is what all three shells share: the field inside the control
/// paints nothing, and the control behaves.
void main() {
  Widget host(Widget child) => MediaQuery(
    data: const MediaQueryData(size: Size(390, 844)),
    child: MaterialApp(
      theme: AppTheme.dark(),
      home: Scaffold(
        body: Padding(padding: const EdgeInsets.all(16), child: child),
      ),
    ),
  );

  late TextEditingController controller;
  late List<String> changes;

  setUp(() {
    controller = TextEditingController();
    changes = <String>[];
  });

  tearDown(() => controller.dispose());

  Widget field() => AppSearchField(
    controller: controller,
    hint: 'Search your music',
    onChanged: changes.add,
  );

  testWidgets('the field inside the control draws no border and no fill', (
    tester,
  ) async {
    await tester.pumpWidget(host(field()));

    final decoration = tester
        .widget<TextField>(find.byType(TextField))
        .decoration!;
    expect(decoration.filled, isFalse);
    for (final border in [
      decoration.border,
      decoration.enabledBorder,
      decoration.focusedBorder,
      decoration.disabledBorder,
      decoration.errorBorder,
      decoration.focusedErrorBorder,
    ]) {
      expect(border, InputBorder.none);
    }
  });

  testWidgets('the plain text field is borderless inside its own well too', (
    tester,
  ) async {
    await tester.pumpWidget(host(AppTextField(controller: controller)));

    final decoration = tester
        .widget<TextField>(find.byType(TextField))
        .decoration!;
    expect(decoration.filled, isFalse);
    expect(decoration.enabledBorder, InputBorder.none);
    expect(decoration.focusedBorder, InputBorder.none);
  });

  testWidgets('nothing to clear until there is something to clear', (
    tester,
  ) async {
    await tester.pumpWidget(host(field()));

    // The trailing control is absent rather than invisible: an empty field
    // with a dimmed × in it invites a tap that does nothing.
    expect(find.byType(IconButton), findsNothing);
    expect(
      find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.label == 'Clear search',
      ),
      findsNothing,
    );

    await tester.enterText(find.byType(TextField), 'lost frog');
    await tester.pump();

    expect(changes.last, 'lost frog');
    expect(_clearFinder(), findsOneWidget);
  });

  testWidgets('clearing empties the field and tells the screen', (
    tester,
  ) async {
    await tester.pumpWidget(host(field()));
    await tester.enterText(find.byType(TextField), 'lost frog');
    await tester.pump();

    await tester.tap(_clearFinder());
    await tester.pump();

    expect(controller.text, isEmpty);
    // The screen has to hear it: the query is held outside this widget, and a
    // cleared field whose results are still on screen is the worst of both.
    expect(changes.last, '');
    expect(_clearFinder(), findsNothing);
  });

  testWidgets('the caller\'s focus node is the one the field uses', (
    tester,
  ) async {
    // The desktop shell's search button focuses this field from outside it.
    // A control that minted its own node would swallow that.
    final node = FocusNode();
    addTearDown(node.dispose);

    await tester.pumpWidget(
      host(
        AppSearchField(
          controller: controller,
          focusNode: node,
          onChanged: changes.add,
        ),
      ),
    );

    node.requestFocus();
    await tester.pump();

    expect(
      tester.widget<TextField>(find.byType(TextField)).focusNode,
      same(node),
    );
    expect(node.hasFocus, isTrue);
  });
}

/// The clear control, whichever shell drew it — an [IconButton] on Material and
/// Windows, a tappable glyph with a spoken label on iOS.
Finder _clearFinder() {
  final material = find.byTooltip('Clear search');
  if (material.evaluate().isNotEmpty) return material;
  return find.byWidgetPredicate(
    (widget) =>
        widget is Semantics && widget.properties.label == 'Clear search',
  );
}
