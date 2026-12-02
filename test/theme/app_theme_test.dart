import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/theme/app_theme.dart';

void main() {
  group('AppTheme M3 compliance', () {
    test('useMaterial3 is enabled', () {
      final theme = AppTheme.lightTheme('purple');
      expect(theme.useMaterial3, isTrue);
    });

    test('AppBar uses zero elevation', () {
      final theme = AppTheme.lightTheme('purple');
      expect(theme.appBarTheme.elevation, 0);
      expect(theme.appBarTheme.scrolledUnderElevation, 0);
    });

    test('Card and NavigationBar use zero elevation', () {
      final theme = AppTheme.lightTheme('purple');
      expect(theme.cardTheme.elevation, 0);
      expect(theme.navigationBarTheme.elevation, 0);
    });

    test('FAB keeps M3 default elevation (not forced to 0)', () {
      final theme = AppTheme.lightTheme('purple');
      // Not overridden — FloatingActionButton falls back to M3 defaults (~6).
      expect(theme.floatingActionButtonTheme.elevation, isNull);
      expect(theme.floatingActionButtonTheme.highlightElevation, isNull);
    });

    test('S1Shape matches Flutter M3 radius scale', () {
      expect(S1Shape.extraSmall, const BorderRadius.all(Radius.circular(4)));
      expect(S1Shape.small, const BorderRadius.all(Radius.circular(8)));
      expect(S1Shape.medium, const BorderRadius.all(Radius.circular(12)));
      expect(S1Shape.large, const BorderRadius.all(Radius.circular(16)));
      expect(S1Shape.extraLarge, const BorderRadius.all(Radius.circular(28)));
    });

    test('segmentedButtonTheme is configured', () {
      final theme = AppTheme.lightTheme('purple');
      final style = theme.segmentedButtonTheme.style;
      expect(style, isNotNull);
      expect(style!.tapTargetSize, MaterialTapTargetSize.padded);
      expect(
        style.shape?.resolve(<WidgetState>{}),
        isA<RoundedRectangleBorder>().having(
          (shape) => shape.borderRadius,
          'borderRadius',
          S1Shape.full,
        ),
      );
    });

    test('tabBarTheme uses colorScheme tokens', () {
      final theme = AppTheme.lightTheme('purple');
      final scheme = theme.colorScheme;
      expect(theme.tabBarTheme.indicatorColor, scheme.primary);
      expect(theme.tabBarTheme.labelColor, scheme.primary);
      expect(theme.tabBarTheme.unselectedLabelColor, scheme.onSurfaceVariant);
    });

    test('themePresets and themeSeeds contain all 8 presets in order', () {
      const expectedOrder = [
        'sand',
        'coral',
        'rose',
        'purple',
        'blue',
        'mint',
        'sage',
        'slate',
      ];
      expect(
        AppTheme.themePresets.map((p) => p.key).toList(),
        expectedOrder,
      );
      expect(AppTheme.themeSeeds.keys.toList(), expectedOrder);
      expect(
        AppTheme.themePresets.map((p) => p.label).toSet().length,
        expectedOrder.length,
      );
      for (final preset in AppTheme.themePresets) {
        expect(preset.label, isNotEmpty);
        expect(AppTheme.themeSeeds[preset.key], preset.seedColor);
        expect(AppTheme.presetFor(preset.key), preset);
      }
      expect(AppTheme.themeSeeds['blue'], const Color(0xFF00639B));
      expect(AppTheme.themeSeeds['sand'], const Color(0xFF825500));
      expect(AppTheme.presetFor('slate').variant, DynamicSchemeVariant.neutral);
    });

    test('all presets maintain surface hierarchy and WCAG AA contrast', () {
      double contrastRatio(Color a, Color b) {
        final la = a.computeLuminance();
        final lb = b.computeLuminance();
        final lighter = la > lb ? la : lb;
        final darker = la > lb ? lb : la;
        return (lighter + 0.05) / (darker + 0.05);
      }

      for (final preset in AppTheme.themePresets) {
        for (final brightness in Brightness.values) {
          final scheme = AppTheme.colorSchemeFor(preset.key, brightness);
          final page = S1Surface.page(scheme);
          final card = S1Surface.card(scheme);
          final reading = S1Surface.reading(scheme);

          if (brightness == Brightness.light) {
            expect(
              card.computeLuminance(),
              greaterThan(page.computeLuminance()),
              reason: '${preset.key} light card should be lighter than page',
            );
          } else {
            expect(
              card.computeLuminance(),
              greaterThan(page.computeLuminance()),
              reason: '${preset.key} dark card should be lighter than page',
            );
          }

          expect(
            contrastRatio(scheme.onPrimary, scheme.primary),
            greaterThanOrEqualTo(4.5),
            reason: '${preset.key} $brightness primary contrast',
          );
          expect(
            contrastRatio(scheme.onSurface, reading),
            greaterThanOrEqualTo(4.5),
            reason: '${preset.key} $brightness reading surface contrast',
          );
        }
      }

      // 烟灰使用 neutral 变体，与默认 tonalSpot 的主色应有所区分。
      final slateNeutral = AppTheme.colorSchemeFor('slate', Brightness.light);
      final slateTonalSpot = ColorScheme.fromSeed(
        seedColor: AppTheme.presetFor('slate').seedColor,
        brightness: Brightness.light,
      );
      expect(slateNeutral.primary, isNot(slateTonalSpot.primary));
    });

    test('surface hierarchy matches Reply canvas / content / chrome', () {
      final light = AppTheme.lightTheme('sand');
      final lightScheme = light.colorScheme;
      // 画布更深；内容奶油沙色；铬件与画布齐平。
      expect(
        light.scaffoldBackgroundColor,
        lightScheme.surfaceContainerHighest,
      );
      expect(light.canvasColor, S1Surface.page(lightScheme));
      expect(light.canvasColor, isNot(lightScheme.surface));
      expect(light.cardTheme.color, lightScheme.surfaceContainerLow);
      expect(
        light.appBarTheme.backgroundColor,
        lightScheme.surfaceContainerHighest,
      );
      expect(
        light.searchBarTheme.backgroundColor?.resolve(const {}),
        lightScheme.surfaceContainerLow,
      );
      expect(
        S1BottomBarStyle.background(lightScheme),
        lightScheme.surfaceContainerHighest,
      );
      expect(
        light.navigationRailTheme.backgroundColor,
        lightScheme.surfaceContainerHighest,
      );
      expect(
        light.floatingActionButtonTheme.backgroundColor,
        lightScheme.primary,
      );
      expect(
        light.floatingActionButtonTheme.foregroundColor,
        lightScheme.onPrimary,
      );
      expect(
        S1Surface.reading(lightScheme),
        lightScheme.surfaceContainerLow,
      );
      expect(S1Surface.reading(lightScheme), S1Surface.card(lightScheme));
      // 卡内嵌套：浅色 High/Highest，深于 Low 帖卡。
      expect(
        S1Surface.nestedPanel(lightScheme),
        lightScheme.surfaceContainerHigh,
      );
      expect(
        S1Surface.nestedPanelItem(lightScheme),
        lightScheme.surfaceContainerHighest,
      );
      expect(
        S1Surface.nestedPanel(lightScheme),
        isNot(S1Surface.card(lightScheme)),
      );
      expect(
        S1Surface.nestedPanel(lightScheme),
        isNot(S1Surface.reading(lightScheme)),
      );
      // 弱浮层：与帖卡、画布均错开。
      expect(
        S1Surface.floatingControl(lightScheme),
        lightScheme.surfaceContainerHigh,
      );
      expect(
        S1Surface.floatingControl(lightScheme),
        isNot(S1Surface.card(lightScheme)),
      );
      expect(
        S1Surface.floatingControl(lightScheme),
        isNot(S1Surface.page(lightScheme)),
      );

      final dark = AppTheme.darkTheme('sand');
      final darkScheme = dark.colorScheme;
      expect(dark.scaffoldBackgroundColor, darkScheme.surfaceContainerLowest);
      expect(dark.canvasColor, S1Surface.page(darkScheme));
      expect(dark.cardTheme.color, darkScheme.surfaceContainer);
      expect(
        S1Surface.reading(darkScheme),
        darkScheme.surfaceContainer,
      );
      expect(S1Surface.reading(darkScheme), S1Surface.card(darkScheme));
      expect(
        S1Surface.reading(darkScheme),
        isNot(darkScheme.surfaceContainerLow),
      );
      expect(
        S1Surface.reading(darkScheme),
        isNot(darkScheme.surfaceContainerHigh),
      );
      expect(
        S1Surface.reading(darkScheme).computeLuminance(),
        greaterThan(S1Surface.page(darkScheme).computeLuminance()),
      );
      expect(
        S1BottomBarStyle.background(darkScheme),
        darkScheme.surfaceContainerLowest,
      );
      // 深色嵌套：High 亮于 Container 内容卡；条目 Highest 再抬一档。
      expect(
        S1Surface.nestedPanel(darkScheme),
        darkScheme.surfaceContainerHigh,
      );
      expect(
        S1Surface.nestedPanelItem(darkScheme),
        darkScheme.surfaceContainerHighest,
      );
      expect(
        S1Surface.nestedPanel(darkScheme),
        isNot(S1Surface.card(darkScheme)),
      );
      expect(
        S1Surface.nestedPanel(darkScheme),
        isNot(S1Surface.reading(darkScheme)),
      );
      expect(
        S1Surface.floatingControl(darkScheme),
        darkScheme.surfaceContainerHighest,
      );
      expect(
        S1Surface.floatingControl(darkScheme),
        isNot(S1Surface.card(darkScheme)),
      );
      expect(
        S1Surface.floatingControl(darkScheme),
        isNot(S1Surface.page(darkScheme)),
      );
    });

    test('cards and chips are borderless tonal surfaces', () {
      final theme = AppTheme.lightTheme('sand');
      final cardShape = theme.cardTheme.shape;
      expect(cardShape, isA<RoundedRectangleBorder>());
      expect(
        (cardShape! as RoundedRectangleBorder).side,
        BorderSide.none,
      );
      expect(theme.cardTheme.surfaceTintColor, Colors.transparent);
      expect(theme.chipTheme.side, BorderSide.none);
      expect(
        (theme.chipTheme.shape! as RoundedRectangleBorder).side,
        BorderSide.none,
      );
    });

    test('custom and unknown theme colors fall back to the default preset', () {
      expect(AppTheme.normalizeThemeColorKey('#2B2930'), 'sand');
      expect(AppTheme.normalizeThemeColorKey('unknown'), 'sand');
      expect(AppTheme.normalizeThemeColorKey('sage'), 'sage');
      expect(AppTheme.normalizeThemeColorKey('indigo'), 'rose');
      expect(AppTheme.normalizeThemeColorKey('orange'), 'sand');
      expect(AppTheme.normalizeThemeColorKey('sand'), 'sand');
      expect(
        AppTheme.lightTheme('#2B2930').colorScheme,
        AppTheme.lightTheme('sand').colorScheme,
      );
    });

    test('dark theme preserves M3 settings', () {
      final theme = AppTheme.darkTheme('blue');
      expect(theme.useMaterial3, isTrue);
      expect(theme.appBarTheme.elevation, 0);
      expect(theme.cardTheme.elevation, 0);
    });

    test('fromColorScheme works with dynamic color scheme', () {
      final scheme = ColorScheme.fromSeed(
        seedColor: Colors.teal,
        brightness: Brightness.light,
      );
      final theme = AppTheme.fromColorScheme(scheme);
      expect(theme.useMaterial3, isTrue);
      expect(theme.colorScheme.primary, scheme.primary);
    });

    test('progressIndicatorTheme is configured', () {
      final theme = AppTheme.lightTheme('purple');
      expect(theme.progressIndicatorTheme.color, theme.colorScheme.primary);
    });

    test('badgeTheme and checkboxTheme are configured', () {
      final theme = AppTheme.lightTheme('purple');
      expect(
        theme.badgeTheme.backgroundColor,
        theme.colorScheme.secondaryContainer,
      );
      expect(theme.checkboxTheme.checkColor, isNotNull);
    });

    test('S1Typography defaults match settings', () {
      expect(S1Typography.defaultBodySize, 14);
      expect(S1Typography.defaultCodeSize, 12);
      // 阅读行高独立于 UI 主题的 bodyMedium.height（M3 的 1.43）。
      expect(S1Typography.readingLineHeight, 1.6);
    });

    test('normalizeBodySize snaps stale values to the nearest step', () {
      expect(S1Typography.normalizeBodySize(3), 12);
      expect(S1Typography.normalizeBodySize(15), 14);
      expect(S1Typography.normalizeBodySize(17), 16);
      expect(S1Typography.normalizeBodySize(18), 18);
      expect(S1Typography.normalizeBodySize(99), 20);
    });

    test('desktop themes pin a system CJK family (no bundled TTF)', () {
      final previous = debugDefaultTargetPlatformOverride;
      addTearDown(() => debugDefaultTargetPlatformOverride = previous);

      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final windows = AppTheme.lightTheme('sand');
      // 拉丁走 Segoe UI Variable，CJK 靠回退链落到雅黑。
      expect(
        windows.textTheme.bodyMedium?.fontFamily,
        'Segoe UI Variable Text',
      );
      expect(
        windows.textTheme.bodyMedium?.fontFamilyFallback,
        containsAll(['Segoe UI', 'Microsoft YaHei UI', 'SimHei']),
      );
      // 大字号档换 Display 光学尺寸，正文档不动。
      expect(
        windows.textTheme.titleLarge?.fontFamily,
        'Segoe UI Variable Display',
      );
      expect(
        windows.textTheme.bodyMedium?.fontFamily,
        isNot(windows.textTheme.titleLarge?.fontFamily),
      );

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final android = AppTheme.lightTheme('sand');
      expect(
        android.textTheme.bodyMedium?.fontFamily,
        isNot('Microsoft YaHei UI'),
      );

      // 自定义字体优先，不做任何平台微调。
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final custom =
          AppTheme.lightTheme('sand', customFontFamily: 'S1CustomFont');
      expect(custom.textTheme.bodyMedium?.fontFamily, 'S1CustomFont');
      expect(custom.textTheme.titleLarge?.fontFamily, 'S1CustomFont');
      expect(
        custom.textTheme.bodyMedium?.fontFamilyFallback,
        containsAll(['Segoe UI Variable Text', 'Microsoft YaHei UI']),
      );
    });
  });
}
