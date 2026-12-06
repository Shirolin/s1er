import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/theme/app_theme.dart';
import 'package:s1er/widgets/settings/theme_color_picker.dart';

import '../../helpers/test_theme.dart';

void main() {
  group('ThemeColorPicker', () {
    Future<void> pumpPicker(
      WidgetTester tester, {
      required Size surfaceSize,
      String selectedKey = 'sand',
      ValueChanged<String>? onChanged,
      bool dark = false,
    }) async {
      tester.view.physicalSize = surfaceSize;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        wrapWithAppTheme(
          Padding(
            padding: const EdgeInsets.all(20),
            child: ThemeColorPicker(
              selectedKey: selectedKey,
              onChanged: onChanged ?? (_) {},
            ),
          ),
          seed: selectedKey,
          dark: dark,
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets(
        'renders all 8 presets without overflow on compact and wide widths',
        (tester) async {
      for (final size in const [
        Size(320, 800),
        Size(360, 800),
        Size(840, 800),
      ]) {
        for (final dark in const [false, true]) {
          await pumpPicker(
            tester,
            surfaceSize: size,
            selectedKey: 'sand',
            dark: dark,
          );

          expect(tester.takeException(), isNull);
          for (final preset in AppTheme.themePresets) {
            expect(find.text(preset.label), findsOneWidget);
          }
        }
      }
    });

    testWidgets(
        'invokes onChanged and exposes semantics & >=48dp touch targets',
        (tester) async {
      String? picked;
      await pumpPicker(
        tester,
        surfaceSize: const Size(360, 800),
        selectedKey: 'sand',
        onChanged: (key) => picked = key,
      );

      final semanticsHandle = tester.ensureSemantics();
      try {
        // 校验选中与未选中语义及最小 48dp 触控目标。
        for (final preset in AppTheme.themePresets) {
          final optionFinder = find.bySemanticsLabel('${preset.label}主题');
          expect(optionFinder, findsOneWidget);
          final rect = tester.getRect(optionFinder);
          expect(rect.width, greaterThanOrEqualTo(48));
          expect(rect.height, greaterThanOrEqualTo(48));
        }

        expect(
          tester.getSemantics(find.bySemanticsLabel('暖沙主题')),
          matchesSemantics(
            label: '暖沙主题',
            hasSelectedState: true,
            isSelected: true,
            isButton: true,
          ),
        );
        expect(
          tester.getSemantics(find.bySemanticsLabel('薄荷主题')),
          matchesSemantics(
            label: '薄荷主题',
            hasSelectedState: true,
            isSelected: false,
            isButton: true,
          ),
        );

        await tester.tap(find.bySemanticsLabel('薄荷主题'));
        await tester.pump();
        expect(picked, 'mint');

        await tester.tap(find.bySemanticsLabel('烟灰主题'));
        await tester.pump();
        expect(picked, 'slate');
      } finally {
        semanticsHandle.dispose();
      }
    });
  });
}
