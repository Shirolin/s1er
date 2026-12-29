import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/utils/bbcode_parser.dart';
import 'package:s1er/utils/post_image_index_counter.dart';

void main() {
  group('BbcodeParser post images', () {
    test('preserves anchor href and img src from div.img', () {
      final html = File('test/fixtures/post_images/stage1st_anchor.html')
          .readAsStringSync();
      final parsed = BbcodeParser.parse(html);

      expect(parsed, contains('class="post-image"'));
      expect(parsed, contains('data-preview='));
      expect(parsed, contains('.thumb.jpg'));
      expect(parsed, contains('data-full='));
      expect(parsed, contains('185034y9rw9og8zgzdgct8.png"'));
      expect(parsed, isNot(contains('<img')));
    });

    test(
        'external single-url div.img becomes post-image with same preview/full',
        () {
      final html = File('test/fixtures/post_images/external_single.html')
          .readAsStringSync();
      final parsed = BbcodeParser.parse(html);

      expect(parsed, contains('class="post-image"'));
      expect(parsed, contains('data-preview="https://p.sda1.dev/'));
      expect(parsed, contains('data-full="https://p.sda1.dev/'));
    });

    test('album-wrapped aimg uses img src and drops viewthread href', () {
      final html = File('test/fixtures/post_images/discuz_album_aimg.html')
          .readAsStringSync();
      final parsed = BbcodeParser.parse(html);

      expect(parsed, contains('class="post-image"'));
      expect(
        parsed,
        contains(
          'data-preview="https://img.stage1st.com/forum/202609/04/161112dww7htno7lgfcyet.png"',
        ),
      );
      expect(
        parsed,
        contains(
          'data-full="https://img.stage1st.com/forum/202609/04/161112dww7htno7lgfcyet.png"',
        ),
      );
      expect(parsed, isNot(contains('from=album')));
      expect(parsed, isNot(contains('class="orange"')));
      expect(parsed, isNot(contains('<img')));
    });

    test('mixed text+img anchor keeps the text link and lifts the image', () {
      const src = 'https://img.stage1st.com/forum/202609/04/a.png';
      final parsed = BbcodeParser.parse(
        '<a href="https://example.com/page">查看<img src="$src" /></a>',
      );

      expect(parsed, contains('class="post-image"'));
      expect(parsed, contains('data-preview="$src"'));
      expect(parsed, contains('href="https://example.com/page"'));
      expect(parsed, contains('查看'));
      expect(
        parsed.indexOf('class="post-image"'),
        greaterThan(parsed.indexOf('</a>')),
      );
    });

    test('[img] bbcode keeps single URL for stage1st attachment', () {
      const src = 'https://img.stage1st.com/forum/2024/01/a.png';
      final parsed = BbcodeParser.parse('[img]$src[/img]');

      expect(parsed, contains('class="post-image"'));
      expect(parsed, contains('data-preview="$src"'));
      expect(parsed, contains('data-full="$src"'));
    });

    test('[backcolor] becomes background-color span', () {
      final parsed = BbcodeParser.parse('[backcolor=yellow]mark[/backcolor]');
      expect(parsed, contains('background-color:yellow'));
      expect(parsed, contains('mark'));
    });

    test('[hide=N] and [hide] both become hide-content', () {
      final credit = BbcodeParser.parse('[hide=5]secret[/hide]');
      expect(credit, contains('class="hide-content"'));
      expect(credit, contains('secret'));
      expect(credit, isNot(contains('hide=5')));

      final plain = BbcodeParser.parse('[hide]plain[/hide]');
      expect(plain, contains('class="hide-content"'));
      expect(plain, contains('plain'));
    });

    test('extractImages reads data-preview attributes', () {
      const html =
          '<span class="post-image" data-preview="https://a/p.jpg" data-full="https://a/f.jpg"></span>';
      expect(BbcodeParser.extractImages(html), ['https://a/p.jpg']);
    });

    test('extractShareImageUrls includes preview and full URLs', () {
      const html =
          '<span class="post-image" data-preview="https://a/p.jpg" data-full="https://a/f.jpg"></span>';
      expect(
        BbcodeParser.extractShareImageUrls(html),
        ['https://a/p.jpg', 'https://a/f.jpg'],
      );
    });

    test('assigns sequential data-image-index per post floor', () {
      final counter = PostImageIndexCounter();
      final parsed = BbcodeParser.parse(
        '[img]https://example.com/1.jpg[/img]'
        '[img]https://example.com/2.jpg[/img]',
        imageIndexCounter: counter,
      );

      expect(parsed, contains('data-image-index="0"'));
      expect(parsed, contains('data-image-index="1"'));
      expect(counter.assignedCount, 2);
      expect(BbcodeParser.countPostImages(parsed), 2);
    });

    test('emoticons do not receive data-image-index', () {
      final counter = PostImageIndexCounter();
      final parsed = BbcodeParser.parse(
        '[f:001][img]https://example.com/p.jpg[/img]',
        imageIndexCounter: counter,
      );

      expect(parsed, contains('emoticon'));
      expect(parsed, contains('data-image-index="0"'));
      expect(counter.assignedCount, 1);
    });

    test('converts multi-pack emoticon entities', () {
      final parsed = BbcodeParser.parse('[f:001][c:002][a:003]');
      expect(parsed, contains('data-code="f:001"'));
      expect(parsed, contains('data-code="c:002"'));
      expect(parsed, contains('data-code="a:003"'));
    });

    test('escapes url/img attribute breakout and rejects unsafe colors', () {
      final brokenUrl = BbcodeParser.parse(
        '[url=https://a.com" data-x="1]t[/url]',
      );
      expect(brokenUrl, contains('href="https://a.com&quot; data-x=&quot;1"'));
      expect(brokenUrl, isNot(contains('data-x="1"')));

      final badColor = BbcodeParser.parse(
        '[color=red;background-image:url(https://t.example/p)]hi[/color]',
      );
      expect(badColor, isNot(contains('background-image')));
      expect(badColor, contains('hi'));

      final okColor = BbcodeParser.parse('[color=#ff0000]red[/color]');
      expect(okColor, contains('color:#ff0000'));
    });

    test('strips ratelog h3.psth and div[id^="ratelog_"]', () {
      const input = '正常内容<h3 class="psth xs1">评分</h3>'
          '<div id="ratelog_69941195"><ul class="post_box cl"><li>black -2</li></ul></div>'
          '尾部正常内容';
      final parsed = BbcodeParser.parse(input);
      expect(parsed, contains('正常内容'));
      expect(parsed, contains('尾部正常内容'));
      expect(parsed, isNot(contains('评分')));
      expect(parsed, isNot(contains('ratelog_69941195')));
      expect(parsed, isNot(contains('black -2')));
    });

    test('extracts quote headers and tags depth class', () {
      const input = '<blockquote>'
          '<font size="2"><a href="forum.php?mod=redirect&amp;goto=findpost&amp;pid=123&amp;ptid=456"><font color="#999999">Author 发表于 2026-7-20 12:00</font></a></font><br/>'
          '<blockquote>Nested quote</blockquote>'
          'Outer quote'
          '</blockquote>';
      final parsed = BbcodeParser.parse(input);
      expect(parsed, contains('class="quote-depth-1"'));
      expect(parsed, contains('class="quote-depth-2"'));
      expect(
        parsed,
        contains(
          '<quote-header author="Author 发表于 2026-7-20 12:00" href="forum.php?mod=redirect&amp;goto=findpost&amp;pid=123&amp;ptid=456"></quote-header>',
        ),
      );
    });

    test('converts div.reply_wrap to blockquote and parses correctly', () {
      const input = '<div class="reply_wrap">'
          '<font color="#999999">User 发表于 2026-7-21 11:00</font><br/>'
          'Quote content'
          '</div>';
      final parsed = BbcodeParser.parse(input);
      expect(parsed, contains('<blockquote class="reply_wrap quote-depth-1">'));
      expect(
        parsed,
        contains(
          '<quote-header author="User 发表于 2026-7-21 11:00" href=""></quote-header>',
        ),
      );
      expect(parsed, contains('Quote content'));
    });
  });

  group('form and media tag stripping', () {
    test('removes empty input/button/select and replaces textarea with text',
        () {
      const input = '<input type="text" placeholder="搜索" />'
          '<button>确定</button>'
          '<select><option>A</option></select>'
          '<textarea>内容</textarea>';
      final parsed = BbcodeParser.parse(input);
      expect(parsed, isNot(contains('<input')));
      expect(parsed, isNot(contains('<button')));
      expect(parsed, isNot(contains('<select')));
      expect(parsed, isNot(contains('<textarea')));
      expect(parsed, contains('确定'));
      expect(parsed, contains('内容'));
    });

    test('removes media embed tags entirely', () {
      const input = '<iframe src="https://example.com/embed"></iframe>'
          '<video src="foo.mp4"></video>'
          '<audio src="bar.mp3"></audio>';
      final parsed = BbcodeParser.parse(input);
      expect(parsed, isNot(contains('<iframe')));
      expect(parsed, isNot(contains('<video')));
      expect(parsed, isNot(contains('<audio')));
    });

    test('strips form tags from real-world "moyu" post content', () {
      // Simulate the taxiom post that caused native crashes.
      const input = '摸鱼模式<br/>'
          '<input type="text" placeholder="Stage1st 用户 ID" />'
          '<button>获取画像</button>'
          '<textarea>结果会显示在这里。</textarea>'
          '<select><option>deepseek-v4-pro</option></select>';
      final parsed = BbcodeParser.parse(input);
      expect(parsed, contains('摸鱼模式'));
      expect(parsed, isNot(contains('<input')));
      expect(parsed, isNot(contains('<button')));
      expect(parsed, isNot(contains('<textarea')));
      expect(parsed, isNot(contains('<select')));
    });
  });

  group('br and newline normalization', () {
    test(
        'normalizes Discuz HTML single line break <br />\\r\\n to single <br/>',
        () {
      const input = 'Line 1<br />\r\n- Line 2<br />\r\n- Line 3';
      final parsed = BbcodeParser.parse(input);
      expect(parsed, equals('Line 1<br/>- Line 2<br/>- Line 3'));
    });

    test(
        'preserves Discuz HTML double line break <br />\\r\\n<br />\\r\\n as double <br/>',
        () {
      const input = 'Paragraph 1<br />\r\n<br />\r\nParagraph 2';
      final parsed = BbcodeParser.parse(input);
      expect(parsed, equals('Paragraph 1<br/><br/>Paragraph 2'));
    });

    test('normalizes plain text single \\n to single <br/>', () {
      const input = 'Line 1\n- Line 2\n- Line 3';
      final parsed = BbcodeParser.parse(input);
      expect(parsed, equals('Line 1<br/>- Line 2<br/>- Line 3'));
    });

    test('normalizes plain text double \\n\\n to double <br/>', () {
      const input = 'Paragraph 1\n\nParagraph 2';
      final parsed = BbcodeParser.parse(input);
      expect(parsed, equals('Paragraph 1<br/><br/>Paragraph 2'));
    });

    test('drops trailing line breaks', () {
      expect(
        BbcodeParser.parse('Paragraph<br />\r\n<br />\r\n'),
        equals('Paragraph'),
      );
      expect(BbcodeParser.parse('Paragraph<br/>'), equals('Paragraph'));
    });
  });

  group('single-pass DOM normalization and static regex guardrails', () {
    test(
        'handles nested div.reply_wrap, ratelog removal, form/media flattening, '
        'mixed anchor images, and sequential data-image-index in one pass', () {
      const input = '<div class="reply_wrap">'
          '<font size="2"><a href="forum.php?mod=redirect&amp;goto=findpost&amp;pid=101&amp;ptid=202">'
          'OuterUser 发表于 2026-7-20 12:00</a></font><br/>'
          '<div class="reply_wrap">'
          '<font color="#999999">InnerUser 发表于 2026-7-20 11:00</font><br/>'
          'Inner text <img src="https://example.com/quote-img.png" />'
          '</div>'
          'Outer text'
          '</div>'
          '<div class="img"><a href="https://img.stage1st.com/forum/202609/04/full.png">'
          '<img src="https://img.stage1st.com/forum/202609/04/full.png.thumb.jpg" /></a></div>'
          '<a href="https://example.com/item">查看详情'
          '<img src="https://p.sda1.dev/1/inline.jpg" /></a>'
          '<img src="https://static.stage1st.com/image/smiley/face2017/001.png" />'
          '<a href="forum.php?mod=viewthread&amp;tid=1&amp;from=album" class="orange">'
          '<img src="https://img.stage1st.com/forum/202609/04/album.png" /></a>'
          '<input type="text" placeholder="search" />'
          '<button>提交</button>'
          '<select><option>opt1</option></select>'
          '<textarea>笔记</textarea>'
          '<iframe src="https://example.com/embed"></iframe>'
          '<video src="https://example.com/v.mp4"></video>'
          '<h3 class="psth xs1">评分</h3>'
          '<div id="ratelog_99999"><ul class="post_box cl"><li>鹅 +2</li></ul></div>';

      final counter = PostImageIndexCounter();
      final parsed = BbcodeParser.parse(input, imageIndexCounter: counter);

      // Nested div.reply_wrap converted to blockquote with depth classes & headers.
      expect(parsed, contains('<blockquote class="reply_wrap quote-depth-1">'));
      expect(parsed, contains('<blockquote class="reply_wrap quote-depth-2">'));
      expect(
        parsed,
        contains(
          '<quote-header author="OuterUser 发表于 2026-7-20 12:00" '
          'href="forum.php?mod=redirect&amp;goto=findpost&amp;pid=101&amp;ptid=202"></quote-header>',
        ),
      );
      expect(
        parsed,
        contains(
          '<quote-header author="InnerUser 发表于 2026-7-20 11:00" href=""></quote-header>',
        ),
      );
      expect(parsed, contains('Inner text'));
      expect(parsed, contains('Outer text'));

      // RateLog removed.
      expect(parsed, isNot(contains('ratelog_99999')));
      expect(parsed, isNot(contains('评分')));
      expect(parsed, isNot(contains('鹅 +2')));

      // Form & media tags stripped or flattened to text.
      expect(parsed, isNot(contains('<input')));
      expect(parsed, isNot(contains('<button')));
      expect(parsed, isNot(contains('<select')));
      expect(parsed, isNot(contains('<option')));
      expect(parsed, isNot(contains('<textarea')));
      expect(parsed, isNot(contains('<iframe')));
      expect(parsed, isNot(contains('<video')));
      expect(parsed, contains('提交'));
      expect(parsed, contains('opt1'));
      expect(parsed, contains('笔记'));

      // No raw <img> tags left; emoticon does not consume an image index.
      expect(parsed, isNot(contains('<img')));
      expect(parsed, contains('class="emoticon"'));

      // Mixed anchor preserves text link and lifts its post-image span after </a>.
      expect(parsed, contains('<a href="https://example.com/item">查看详情</a>'));
      final mixedAnchorEnd = parsed.indexOf('查看详情</a>');
      final liftedImgPos =
          parsed.indexOf('data-preview="https://p.sda1.dev/1/inline.jpg"');
      expect(liftedImgPos, greaterThan(mixedAnchorEnd));

      // Album-only anchor unwrapped.
      expect(parsed, isNot(contains('from=album')));

      // Sequential data-image-index assigned in document order.
      final idx0 = parsed.indexOf('data-image-index="0"');
      final idx1 = parsed.indexOf('data-image-index="1"');
      final idx2 = parsed.indexOf('data-image-index="2"');
      final idx3 = parsed.indexOf('data-image-index="3"');
      expect(idx0, greaterThanOrEqualTo(0));
      expect(idx1, greaterThan(idx0));
      expect(idx2, greaterThan(idx1));
      expect(idx3, greaterThan(idx2));
      expect(counter.assignedCount, 4);
      expect(BbcodeParser.countPostImages(parsed), 4);
    });

    test(
        'BbcodeParser and BbcodeRenderer contain no inline RegExp allocations '
        'inside hot methods', () {
      final parserSource =
          File('lib/utils/bbcode_parser.dart').readAsStringSync();
      final parserLines = parserSource.split('\n');
      for (var i = 0; i < parserLines.length; i++) {
        final line = parserLines[i];
        if (!line.contains('RegExp(')) continue;
        final prevLine = i > 0 ? parserLines[i - 1] : '';
        final isStaticFinal = line.contains('static final ') ||
            (prevLine.contains('static final ') &&
                !prevLine.trimRight().endsWith(';'));
        expect(
          isStaticFinal,
          isTrue,
          reason:
              'Inline RegExp found in lib/utils/bbcode_parser.dart:${i + 1}: $line',
        );
      }

      final rendererSource =
          File('lib/widgets/bbcode_renderer.dart').readAsStringSync();
      final rendererLines = rendererSource.split('\n');
      for (var i = 0; i < rendererLines.length; i++) {
        final line = rendererLines[i];
        if (!line.contains('RegExp(')) continue;
        final prevLine = i > 0 ? rendererLines[i - 1] : '';
        final isHoisted = line.startsWith('final ') ||
            line.contains('static final ') ||
            ((prevLine.startsWith('final ') ||
                    prevLine.contains('static final ')) &&
                !prevLine.trimRight().endsWith(';'));
        expect(
          isHoisted,
          isTrue,
          reason:
              'Inline RegExp found in lib/widgets/bbcode_renderer.dart:${i + 1}: $line',
        );
      }
    });
  });
}
