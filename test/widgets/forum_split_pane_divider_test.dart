import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/widgets/forum_split_pane_divider.dart';

import '../helpers/test_theme.dart';

void main() {
  tearDown(() {
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic;
  });

  testWidgets('ForumSplitPaneDivider supports keyboard focus and arrow resize',
      (tester) async {
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    final deltas = <double>[];

    await tester.pumpWidget(
      wrapWithAppTheme(
        SizedBox(
          height: 300,
          child: Row(
            children: [
              ForumSplitPaneDivider(onDragDelta: deltas.add),
            ],
          ),
        ),
      ),
    );

    final scheme = Theme.of(
      tester.element(find.byType(ForumSplitPaneDivider)),
    ).colorScheme;

    // Unfocused divider line uses 1px outlineVariant.
    var divider = tester.widget<VerticalDivider>(find.byType(VerticalDivider));
    expect(divider.thickness, 1);
    expect(divider.color, scheme.outlineVariant);

    // Tab focuses the divider and highlights the line.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    divider = tester.widget<VerticalDivider>(find.byType(VerticalDivider));
    expect(divider.thickness, 3);
    expect(divider.color, scheme.primary);

    // Arrow keys adjust by normal step.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();

    // Shift + arrow keys adjust by coarse step.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();

    expect(deltas, [
      ForumSplitPaneDivider.keyboardStep,
      -ForumSplitPaneDivider.keyboardStep,
      ForumSplitPaneDivider.keyboardCoarseStep,
      -ForumSplitPaneDivider.keyboardCoarseStep,
    ]);
  });

  testWidgets('ForumSplitPaneDivider exposes resize semantics and actions',
      (tester) async {
    final handle = tester.ensureSemantics();
    final deltas = <double>[];

    try {
      await tester.pumpWidget(
        wrapWithAppTheme(
          SizedBox(
            height: 300,
            child: Row(
              children: [
                ForumSplitPaneDivider(onDragDelta: deltas.add),
              ],
            ),
          ),
        ),
      );

      final node = tester.getSemantics(find.bySemanticsLabel('调整分栏宽度'));
      expect(node.label, '调整分栏宽度');
      final data = node.getSemanticsData();
      expect(data.hasAction(SemanticsAction.increase), isTrue);
      expect(data.hasAction(SemanticsAction.decrease), isTrue);

      final semanticsFinder = find.semantics.byLabel('调整分栏宽度');
      tester.semantics.increase(semanticsFinder);
      tester.semantics.decrease(semanticsFinder);
      await tester.pump();

      expect(deltas, [
        ForumSplitPaneDivider.keyboardStep,
        -ForumSplitPaneDivider.keyboardStep,
      ]);
    } finally {
      handle.dispose();
    }
  });

  testWidgets(
      'ForumSplitPaneDivider preserves resizeColumn cursor and pointer drag',
      (tester) async {
    final deltas = <double>[];

    await tester.pumpWidget(
      wrapWithAppTheme(
        SizedBox(
          height: 300,
          child: Row(
            children: [
              ForumSplitPaneDivider(onDragDelta: deltas.add),
            ],
          ),
        ),
      ),
    );

    final region = tester.widget<MouseRegion>(
      find.descendant(
        of: find.byType(ForumSplitPaneDivider),
        matching: find.byType(MouseRegion),
      ),
    );
    expect(region.cursor, SystemMouseCursors.resizeColumn);

    await tester.drag(
      find.byType(ForumSplitPaneDivider),
      const Offset(40, 0),
    );
    await tester.pump();

    expect(deltas.fold<double>(0, (sum, d) => sum + d), closeTo(40, 1));
  });
}
