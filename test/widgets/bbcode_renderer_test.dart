import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:s1er/providers/settings_provider.dart';
import 'package:s1er/theme/app_theme.dart';
import 'package:s1er/utils/bbcode_parser.dart';
import 'package:s1er/utils/post_image_index_counter.dart';
import 'package:s1er/widgets/emoticon_widget.dart';
import 'package:s1er/widgets/bbcode_renderer.dart';
import 'package:s1er/widgets/image_viewer.dart';

Widget _wrapBbcode(
  Widget child, {
  AppSettings settings = const AppSettings(),
  bool dark = false,
}) {
  return ProviderScope(
    overrides: [
      settingsProvider.overrideWith(
        () => SettingsNotifier(initial: settings),
      ),
    ],
    child: MaterialApp(
      theme: dark
          ? AppTheme.darkTheme(settings.themeColor)
          : AppTheme.lightTheme(settings.themeColor),
      home: Scaffold(body: child),
    ),
  );
}

void main() {
  group('BbcodeParser (unit)', () {
    test('parses bold tags', () {
      final html = BbcodeParser.parse('[b]hello[/b]');
      expect(html, contains('<b>hello</b>'));
    });

    test('parses italic tags', () {
      final html = BbcodeParser.parse('[i]italic[/i]');
      expect(html, contains('<i>italic</i>'));
    });

    test('parses image tags', () {
      final html = BbcodeParser.parse('[img]https://example.com/pic.jpg[/img]');
      expect(html, contains('post-image'));
      expect(html, contains('https://example.com/pic.jpg'));
    });

    test('parses quote tags', () {
      final html = BbcodeParser.parse('[quote]quoted text[/quote]');
      expect(html, contains('quoted text'));
    });

    test('converts emoticon codes', () {
      final html = BbcodeParser.parse('[f:001]');
      expect(html, contains('emoticon'));
    });

    test('handles nested tags', () {
      final html = BbcodeParser.parse('[b][i]bold and italic[/i][/b]');
      expect(html, contains('bold and italic'));
    });

    test('handles empty input', () {
      final html = BbcodeParser.parse('');
      expect(html, isEmpty);
    });

    test('strips HTML tags for plain text', () {
      final text = BbcodeParser.stripTags('<b>hello</b>');
      expect(text, 'hello');
    });

    test('strips nested tags', () {
      final text = BbcodeParser.stripTags('<div><span>text</span></div>');
      expect(text, 'text');
    });

    test('extracts image URLs from HTML', () {
      const html =
          '<span class="post-image" data-preview="https://example.com/1.jpg" data-full="https://example.com/1.jpg"></span> '
          '<span class="post-image" data-preview="https://example.com/2.jpg" data-full="https://example.com/2.jpg"></span>';
      final images = BbcodeParser.extractImages(html);
      expect(images.length, 2);
      expect(images[0], 'https://example.com/1.jpg');
      expect(images[1], 'https://example.com/2.jpg');
    });

    test('parses URL tags', () {
      final html = BbcodeParser.parse('[url=https://example.com]link[/url]');
      expect(html, contains('href="https://example.com"'));
      expect(html, contains('link'));
    });

    test('parses color tags', () {
      final html = BbcodeParser.parse('[color=red]text[/color]');
      expect(html, contains('color:red'));
      expect(html, contains('text'));
    });

    test('parses size tags', () {
      final html = BbcodeParser.parse('[size=20]big text[/size]');
      expect(html, contains('font-size:20px'));
      expect(html, contains('big text'));
    });
  });

  group('EmoticonWidget', () {
    testWidgets('renders text fallback for unknown code', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const Scaffold(
            body: EmoticonWidget(code: 'unknown'),
          ),
        ),
      );
      expect(find.text('unknown'), findsOneWidget);
    });

    testWidgets('renders text fallback for unmapped emoticon code',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const Scaffold(
            body: EmoticonWidget(code: 'random'),
          ),
        ),
      );
      expect(find.text('random'), findsOneWidget);
    });

    testWidgets('has correct size constraints', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const Scaffold(
            body: EmoticonWidget(code: 'unknown'),
          ),
        ),
      );
      expect(find.byType(EmoticonWidget), findsOneWidget);
    });
  });

  group('BbcodeRenderer', () {
    testWidgets('renders empty string as SizedBox', (tester) async {
      await tester.pumpWidget(
        _wrapBbcode(
          BbcodeRenderer(
            bbcode: '',
            imageIndexCounter: PostImageIndexCounter(),
          ),
        ),
      );
      expect(find.byType(SizedBox), findsOneWidget);
    });

    testWidgets('renders plain text content', (tester) async {
      await tester.pumpWidget(
        _wrapBbcode(
          BbcodeRenderer(
            bbcode: 'Hello world',
            imageIndexCounter: PostImageIndexCounter(),
          ),
        ),
      );
      expect(find.byType(BbcodeRenderer), findsOneWidget);
    });

    testWidgets('body line height uses the reading token, not the M3 UI value',
        (tester) async {
      await tester.pumpWidget(
        _wrapBbcode(
          BbcodeRenderer(
            bbcode: 'Hello world',
            imageIndexCounter: PostImageIndexCounter(),
          ),
        ),
      );
      await tester.pump();

      final body =
          tester.widgetList<RichText>(find.byType(RichText)).firstWhere(
                (rich) => rich.text.toPlainText().contains('Hello world'),
              );

      // 正文样式挂在 span 上（外层 RichText 仍是主题默认样式）。
      final heights = <double?>[];
      body.text.visitChildren((span) {
        if ((span.toPlainText()).contains('Hello world')) {
          heights.add(span.style?.height);
        }
        return true;
      });
      expect(heights, isNotEmpty);
      // M3 的 bodyMedium.height 是 1.43；阅读排版应为 1.6。
      expect(heights.last, closeTo(S1Typography.readingLineHeight, 0.001));
    });

    testWidgets('code block uses the platform mono family, not the body family',
        (tester) async {
      final previous = debugDefaultTargetPlatformOverride;
      // tearDown 晚于 foundation 不变量检查，必须在测试体内还原。
      try {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        final expectedMono = S1Fonts.monoFamily;
        final expectedFallback = S1Fonts.monoFallback('Segoe UI Variable Text');

        await tester.pumpWidget(
          _wrapBbcode(
            BbcodeRenderer(
              bbcode: '<pre>if (a) { b(); }</pre>',
              imageIndexCounter: PostImageIndexCounter(),
            ),
          ),
        );
        await tester.pump();

        final code = tester
            .widgetList<RichText>(find.byType(RichText))
            .where((rich) => rich.text.toPlainText().contains('if (a)'))
            .toList();
        expect(code, isNotEmpty, reason: 'pre block should render as RichText');

        // 等宽族落在代码文本的 span 上；外层 RichText 仍是正文档样式。
        final spans = <TextSpan>[];
        for (final rich in code) {
          rich.text.visitChildren((span) {
            if (span is TextSpan && (span.text ?? '').contains('if (a)')) {
              spans.add(span);
            }
            return true;
          });
        }
        expect(spans, isNotEmpty);
        for (final span in spans) {
          expect(span.style?.fontFamily, expectedMono);
        }
        expect(
          spans
              .map((s) => s.style?.fontFamilyFallback ?? const <String>[])
              .any((fallback) => expectedFallback.every(fallback.contains)),
          isTrue,
        );
      } finally {
        debugDefaultTargetPlatformOverride = previous;
      }
    });

    testWidgets('handles content with quote block', (tester) async {
      await tester.pumpWidget(
        _wrapBbcode(
          BbcodeRenderer(
            bbcode: 'before [quote]quoted[/quote] after',
            imageIndexCounter: PostImageIndexCounter(),
          ),
        ),
      );
      await tester.pump();
      expect(find.textContaining('quoted'), findsOneWidget);
    });

    testWidgets('static quote header hides the jump affordance',
        (tester) async {
      const html = '<blockquote>'
          '<font size="2"><a href="forum.php?mod=redirect&amp;goto=findpost'
          '&amp;pid=123&amp;ptid=456">Author 发表于 2026-7-20 12:00</a>'
          '</font><br/>Quoted</blockquote>';

      await tester.pumpWidget(
        _wrapBbcode(
          BbcodeRenderer(
            bbcode: html,
            imageIndexCounter: PostImageIndexCounter(),
            quoteJumpEnabled: false,
          ),
        ),
      );
      await tester.pump();

      expect(find.byIcon(Icons.format_quote), findsOneWidget);
      expect(find.byIcon(Icons.open_in_new), findsNothing);
      expect(
        find.textContaining('Author', findRichText: true),
        findsOneWidget,
      );
    });

    testWidgets('handles multiple quote blocks', (tester) async {
      await tester.pumpWidget(
        _wrapBbcode(
          BbcodeRenderer(
            bbcode: '[quote]first[/quote]middle[quote]second[/quote]',
            imageIndexCounter: PostImageIndexCounter(),
          ),
        ),
      );
      await tester.pump();
      expect(find.textContaining('first'), findsOneWidget);
      expect(find.textContaining('second'), findsOneWidget);
    });

    testWidgets('handles content without quotes', (tester) async {
      await tester.pumpWidget(
        _wrapBbcode(
          BbcodeRenderer(
            bbcode: '[b]bold[/b]',
            imageIndexCounter: PostImageIndexCounter(),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(BbcodeRenderer), findsOneWidget);
    });

    testWidgets('renders colored text in dark theme', (tester) async {
      await tester.pumpWidget(
        _wrapBbcode(
          BbcodeRenderer(
            bbcode: '[color=red]colored[/color]',
            imageIndexCounter: PostImageIndexCounter(),
          ),
          dark: true,
        ),
      );
      await tester.pump();
      expect(find.textContaining('colored'), findsOneWidget);
    });

    testWidgets('renders sized text in dark theme', (tester) async {
      await tester.pumpWidget(
        _wrapBbcode(
          BbcodeRenderer(
            bbcode: '[size=20]sized text[/size]',
            imageIndexCounter: PostImageIndexCounter(),
          ),
          dark: true,
        ),
      );
      await tester.pump();
      expect(find.textContaining('sized text'), findsOneWidget);
    });

    testWidgets('stripSpecialStyles keeps text while removing author styling',
        (tester) async {
      await tester.pumpWidget(
        _wrapBbcode(
          BbcodeRenderer(
            bbcode:
                '[color=red]red text[/color] [size=20]big[/size] [b]bold[/b]',
            imageIndexCounter: PostImageIndexCounter(),
            stripSpecialStyles: true,
          ),
        ),
      );
      await tester.pump();
      expect(find.textContaining('red text'), findsOneWidget);
      expect(find.textContaining('big'), findsOneWidget);
      expect(find.textContaining('bold'), findsOneWidget);
    });

    testWidgets('renders hide content span without swallowing text',
        (tester) async {
      await tester.pumpWidget(
        _wrapBbcode(
          BbcodeRenderer(
            bbcode: '[hide]secret[/hide]',
            imageIndexCounter: PostImageIndexCounter(),
          ),
          dark: true,
        ),
      );
      await tester.pump();
      // Text may be transparent via Style, but the span must still build.
      expect(find.textContaining('secret'), findsOneWidget);
    });

    testWidgets('renders credit hide [hide=N] like plain hide', (tester) async {
      await tester.pumpWidget(
        _wrapBbcode(
          BbcodeRenderer(
            bbcode: '[hide=10]locked[/hide]',
            imageIndexCounter: PostImageIndexCounter(),
          ),
          dark: true,
        ),
      );
      await tester.pump();
      expect(find.textContaining('locked'), findsOneWidget);
    });

    testWidgets('renders Discuz album-wrapped aimg as ImageViewer',
        (tester) async {
      const html =
          '<a href="forum.php?mod=viewthread&amp;tid=2282979&amp;aid=2134958'
          '&amp;from=album&amp;page=93&amp;mobile=2" class="orange">'
          '<img id="aimg_2134958" '
          'src="https://img.stage1st.com/forum/202609/04/161112dww7htno7lgfcyet.png" '
          'alt="image.png" /></a>';

      await tester.pumpWidget(
        _wrapBbcode(
          BbcodeRenderer(
            bbcode: html,
            imageIndexCounter: PostImageIndexCounter(),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(ImageViewer), findsOneWidget);
    });

    testWidgets('renders near-black author color text in dark theme',
        (tester) async {
      await tester.pumpWidget(
        _wrapBbcode(
          BbcodeRenderer(
            bbcode: '[color=#000000]near black[/color]',
            imageIndexCounter: PostImageIndexCounter(),
          ),
          dark: true,
        ),
      );
      await tester.pump();
      expect(find.textContaining('near black'), findsOneWidget);
    });

    testWidgets('wraps top-level content in SelectionArea', (tester) async {
      await tester.pumpWidget(
        _wrapBbcode(
          BbcodeRenderer(
            bbcode: 'text',
            imageIndexCounter: PostImageIndexCounter(),
          ),
        ),
      );
      expect(find.byType(SelectionArea), findsOneWidget);
      expect(find.byType(Column), findsOneWidget);
    });

    testWidgets('nested quote renderer does not add another SelectionArea',
        (tester) async {
      await tester.pumpWidget(
        _wrapBbcode(
          BbcodeRenderer(
            bbcode: 'before [quote]quoted[/quote] after',
            imageIndexCounter: PostImageIndexCounter(),
          ),
        ),
      );
      expect(find.byType(SelectionArea), findsOneWidget);
    });

    testWidgets('shows expand chip when images exceed per-post limit',
        (tester) async {
      final counter = PostImageIndexCounter();
      var expanded = false;

      await tester.pumpWidget(
        _wrapBbcode(
          StatefulBuilder(
            builder: (context, setState) {
              return BbcodeRenderer(
                bbcode: '[img]https://example.com/1.jpg[/img]'
                    '[img]https://example.com/2.jpg[/img]'
                    '[img]https://example.com/3.jpg[/img]',
                imageIndexCounter: counter,
                imagesExpanded: expanded,
                onExpandImages: () => setState(() => expanded = true),
              );
            },
          ),
          settings: const AppSettings(maxImagesPerPost: 2),
        ),
      );
      await tester.pump();

      expect(find.text('还有 1 张图片，点击展开'), findsOneWidget);
      expect(counter.assignedCount, 3);

      final chip = find.widgetWithText(ActionChip, '还有 1 张图片，点击展开');
      expect(
        find.ancestor(of: chip, matching: find.byType(Center)),
        findsWidgets,
      );

      await tester.tap(chip);
      await tester.pump();
      expect(find.text('还有 1 张图片，点击展开'), findsNothing);
      // Rebuild must re-assign from 0, not accumulate on the shared counter.
      expect(counter.assignedCount, 3);
    });

    testWidgets(
        'does not accumulate image count across rebuilds (false fold chip)',
        (tester) async {
      final counter = PostImageIndexCounter();
      var tick = 0;

      await tester.pumpWidget(
        _wrapBbcode(
          StatefulBuilder(
            builder: (context, setState) {
              return Column(
                children: [
                  Text('tick=$tick'),
                  BbcodeRenderer(
                    bbcode:
                        '<div class="img"><img src="https://p.sda1.dev/1/a.jpg" /></div>',
                    imageIndexCounter: counter,
                    onExpandImages: () {},
                  ),
                  TextButton(
                    onPressed: () => setState(() => tick++),
                    child: const Text('rebuild'),
                  ),
                ],
              );
            },
          ),
        ),
      );
      await tester.pump();

      expect(counter.assignedCount, 1);
      expect(find.textContaining('还有'), findsNothing);

      // Simulate PostItem rebuilds (rate-log / settings / keep-alive).
      for (var i = 0; i < 20; i++) {
        await tester.tap(find.text('rebuild'));
        await tester.pump();
      }

      expect(counter.assignedCount, 1);
      expect(find.textContaining('还有'), findsNothing);
    });

    testWidgets('refreshes link color when theme seed changes', (tester) async {
      Color? linkColor() {
        Color? walk(InlineSpan span) {
          if (span is TextSpan) {
            if (span.text?.contains('themed link') == true &&
                span.style?.color != null) {
              return span.style!.color;
            }
            for (final child in span.children ?? const <InlineSpan>[]) {
              final found = walk(child);
              if (found != null) return found;
            }
          }
          return null;
        }

        for (final rich in tester.widgetList<RichText>(find.byType(RichText))) {
          final found = walk(rich.text);
          if (found != null) return found;
        }
        return null;
      }

      await tester.pumpWidget(
        const _ThemeSwitchBbcodeHost(),
      );
      await tester.pump();

      final purpleLink = linkColor();
      final purplePrimary = Theme.of(
        tester.element(find.byType(BbcodeRenderer)),
      ).colorScheme.primary;
      expect(purpleLink, isNotNull);

      await tester.tap(find.text('switch theme'));
      await tester.pump();

      final bluePrimary = Theme.of(
        tester.element(find.byType(BbcodeRenderer)),
      ).colorScheme.primary;
      expect(bluePrimary, isNot(equals(purplePrimary)));

      final blueLink = linkColor();
      expect(blueLink, isNotNull);
      expect(blueLink, equals(bluePrimary));
    });

    testWidgets('link TextSpans use click mouse cursor', (tester) async {
      MouseCursor? linkCursor() {
        MouseCursor? walk(InlineSpan span) {
          if (span is TextSpan) {
            if (span.recognizer != null) {
              return span.mouseCursor;
            }
            for (final child in span.children ?? const <InlineSpan>[]) {
              final found = walk(child);
              if (found != null) return found;
            }
          }
          return null;
        }

        for (final rich in tester.widgetList<RichText>(find.byType(RichText))) {
          final found = walk(rich.text);
          if (found != null) return found;
        }
        return null;
      }

      await tester.pumpWidget(
        _wrapBbcode(
          BbcodeRenderer(
            bbcode: '[url=https://example.com]clickable link[/url]',
            imageIndexCounter: PostImageIndexCounter(),
          ),
        ),
      );
      await tester.pump();

      expect(linkCursor(), SystemMouseCursors.click);
    });

    testWidgets('opens forum links with the App router', (tester) async {
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => Scaffold(
              body: BbcodeRenderer(
                bbcode:
                    '[url=https://bbs.stage1st.com/2b/forum.php?mod=viewthread&tid=123&page=2]论坛链接[/url]',
                imageIndexCounter: PostImageIndexCounter(),
              ),
            ),
          ),
          GoRoute(
            path: '/thread/:tid',
            builder: (context, state) => Scaffold(
              body: Text('主题 ${state.pathParameters['tid']}'),
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsProvider.overrideWith(() => SettingsNotifier()),
          ],
          child: MaterialApp.router(
            theme: AppTheme.lightTheme('purple'),
            routerConfig: router,
          ),
        ),
      );

      await tester.tapOnText(find.textRange.ofSubstring('论坛链接'));
      await tester.pumpAndSettle();

      expect(router.state.uri.toString(), '/thread/123?page=2');
      expect(find.text('主题 123'), findsOneWidget);
    });

    testWidgets(
        'hidden-image expand chip is reachable via Tab and activates via keyboard',
        (tester) async {
      var expandCount = 0;

      await tester.pumpWidget(
        _wrapBbcode(
          BbcodeRenderer(
            bbcode: '[img]https://example.com/1.jpg[/img]'
                '[img]https://example.com/2.jpg[/img]'
                '[img]https://example.com/3.jpg[/img]',
            imageIndexCounter: PostImageIndexCounter(),
            onExpandImages: () => expandCount++,
          ),
          settings: const AppSettings(maxImagesPerPost: 2),
        ),
      );
      await tester.pump();

      final chipFinder = find.widgetWithText(ActionChip, '还有 1 张图片，点击展开');
      expect(chipFinder, findsOneWidget);
      expect(
        find.ancestor(of: chipFinder, matching: find.byType(ExcludeFocus)),
        findsNothing,
      );

      // Tab until the ActionChip (or its descendant focus node) has primary focus.
      var reachedChip = false;
      for (var i = 0; i < 12; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final primary = FocusManager.instance.primaryFocus;
        if (primary != null &&
            primary.context != null &&
            find
                .ancestor(
                  of: find.byElementPredicate((e) => e == primary.context),
                  matching: chipFinder,
                )
                .evaluate()
                .isNotEmpty) {
          reachedChip = true;
          break;
        }
      }
      expect(
        reachedChip,
        isTrue,
        reason: 'Tab traversal should reach the hidden-image ActionChip',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(expandCount, 1);

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(expandCount, 2);
    });

    testWidgets(
        'pointer tap on hidden-image expand chip does not jump list scroll offset',
        (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      var expanded = false;

      await tester.pumpWidget(
        _wrapBbcode(
          StatefulBuilder(
            builder: (context, setState) {
              return ListView(
                controller: controller,
                children: [
                  const SizedBox(height: 500, child: Text('Floor 1')),
                  BbcodeRenderer(
                    bbcode: 'Floor 2 body '
                        '[img]https://example.com/1.jpg[/img]'
                        '[img]https://example.com/2.jpg[/img]'
                        '[img]https://example.com/3.jpg[/img]',
                    imageIndexCounter: PostImageIndexCounter(),
                    imagesExpanded: expanded,
                    onExpandImages: () => setState(() => expanded = true),
                  ),
                  const SizedBox(height: 800, child: Text('Floor 3')),
                ],
              );
            },
          ),
          settings: const AppSettings(maxImagesPerPost: 2),
        ),
      );
      await tester.pump();

      controller.jumpTo(450);
      await tester.pump();
      final offsetBefore = controller.offset;

      final chip = find.widgetWithText(ActionChip, '还有 1 张图片，点击展开');
      expect(chip, findsOneWidget);

      await tester.tap(chip);
      await tester.pumpAndSettle();

      expect(expanded, isTrue);
      expect(controller.offset, closeTo(offsetBefore, 0.1));
    });
  });
}

class _ThemeSwitchBbcodeHost extends StatefulWidget {
  const _ThemeSwitchBbcodeHost();

  @override
  State<_ThemeSwitchBbcodeHost> createState() => _ThemeSwitchBbcodeHostState();
}

class _ThemeSwitchBbcodeHostState extends State<_ThemeSwitchBbcodeHost> {
  String _seed = 'purple';

  @override
  Widget build(BuildContext context) {
    return ProviderScope(
      overrides: [
        settingsProvider.overrideWith(
          () => SettingsNotifier(
            initial: AppSettings(themeColor: _seed),
          ),
        ),
      ],
      child: MaterialApp(
        key: ValueKey(_seed),
        theme: AppTheme.lightTheme(_seed),
        home: Scaffold(
          body: Column(
            children: [
              BbcodeRenderer(
                bbcode: '[url=https://example.com]themed link[/url]',
                imageIndexCounter: PostImageIndexCounter(),
              ),
              FilledButton(
                onPressed: () => setState(() => _seed = 'blue'),
                child: const Text('switch theme'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
