import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/theme/app_theme.dart';
import 'package:s1er/widgets/s1_click_region.dart';
import '../helpers/test_theme.dart';

void main() {
  tearDown(() {
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic;
  });

  testWidgets('S1ClickRegion uses click cursor when onTap is set',
      (tester) async {
    await tester.pumpWidget(
      wrapWithAppTheme(
        const S1ClickRegion(
          onTap: _noop,
          child: Text('tap'),
        ),
      ),
    );

    final region = tester.widget<MouseRegion>(
      find.descendant(
        of: find.byType(S1ClickRegion),
        matching: find.byType(MouseRegion),
      ),
    );
    expect(region.cursor, SystemMouseCursors.click);
  });

  testWidgets('S1ClickRegion defers cursor when not tappable', (tester) async {
    await tester.pumpWidget(
      wrapWithAppTheme(
        const S1ClickRegion(
          child: Text('static'),
        ),
      ),
    );

    final region = tester.widget<MouseRegion>(
      find.descendant(
        of: find.byType(S1ClickRegion),
        matching: find.byType(MouseRegion),
      ),
    );
    expect(region.cursor, MouseCursor.defer);
  });

  testWidgets(
      'S1ClickRegion receives focus via Tab and activates onTap on Enter and Space',
      (tester) async {
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    var tapCount = 0;

    await tester.pumpWidget(
      wrapWithAppTheme(
        S1ClickRegion(
          onTap: () => tapCount++,
          child: const Text('activate me'),
        ),
      ),
    );

    // Initially unfocused — no foreground focus indicator.
    expect(
      find.descendant(
        of: find.byType(S1ClickRegion),
        matching: find.byWidgetPredicate(
          (w) =>
              w is DecoratedBox && w.position == DecorationPosition.foreground,
        ),
      ),
      findsNothing,
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    // Focus indicator is visible in traditional keyboard highlight mode.
    final focusBox = tester.widget<DecoratedBox>(
      find.descendant(
        of: find.byType(S1ClickRegion),
        matching: find.byWidgetPredicate(
          (w) =>
              w is DecoratedBox && w.position == DecorationPosition.foreground,
        ),
      ),
    );
    final decoration = focusBox.decoration as BoxDecoration;
    final scheme =
        Theme.of(tester.element(find.byType(S1ClickRegion))).colorScheme;
    expect(decoration.border, Border.all(color: scheme.primary, width: 2));

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(tapCount, 1);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(tapCount, 2);
  });

  testWidgets('S1ClickRegion exposes button semantics and optional label',
      (tester) async {
    final handle = tester.ensureSemantics();
    try {
      await tester.pumpWidget(
        wrapWithAppTheme(
          Column(
            children: [
              const S1ClickRegion(
                onTap: _noop,
                child: Text('默认标签'),
              ),
              const S1ClickRegion(
                onTap: _noop,
                semanticLabel: '自定义标签',
                child: Text('子节点文案'),
              ),
              Semantics(
                button: true,
                label: '外层按钮',
                excludeSemantics: true,
                child: const S1ClickRegion(
                  excludeFromSemantics: true,
                  onTap: _noop,
                  child: Text('不重复'),
                ),
              ),
            ],
          ),
        ),
      );

      final defaultNode = tester.getSemantics(find.text('默认标签'));
      expect(defaultNode.label, '默认标签');
      expect(defaultNode.flagsCollection.isButton, isTrue);

      final customFinder = find.bySemanticsLabel('自定义标签');
      expect(customFinder, findsOneWidget);
      final customNode = tester.getSemantics(customFinder);
      expect(customNode.label, '自定义标签');
      expect(customNode.flagsCollection.isButton, isTrue);

      final outerFinder = find.bySemanticsLabel('外层按钮');
      expect(outerFinder, findsOneWidget);
      final outerNode = tester.getSemantics(outerFinder);
      expect(outerNode.flagsCollection.isButton, isTrue);
      // Verify no nested S1ClickRegion Semantics(button: true) inside outer.
      expect(
        find.descendant(
          of: find.byType(S1ClickRegion).last,
          matching: find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.button == true,
          ),
        ),
        findsNothing,
      );
    } finally {
      handle.dispose();
    }
  });

  testWidgets('S1ClickRegion works without a Material ancestor',
      (tester) async {
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    var tapped = false;

    final theme = AppTheme.lightTheme(AppTheme.defaultThemeColorKey);
    await tester.pumpWidget(
      WidgetsApp(
        color: theme.colorScheme.primary,
        pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) =>
            PageRouteBuilder<T>(
          settings: settings,
          pageBuilder: (context, _, __) => builder(context),
        ),
        home: Theme(
          data: theme,
          child: S1ClickRegion(
            onTap: () => tapped = true,
            child: const Text('no material'),
          ),
        ),
      ),
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(tapped, isTrue);
    expect(find.byType(Material), findsNothing);
  });
}

void _noop() {}
