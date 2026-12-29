import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/models/post.dart';
import 'package:s1er/models/post_attachment.dart';
import 'package:s1er/utils/bbcode_parser.dart';

/// 论坛登录态下 `postlist[].attachments` 会按 aid 给出附件元数据，
/// 正文仍是 `[attach]aid[/attach]`。这里锁定「按下发数据还原」的规则。
void main() {
  const imageAttachment = PostAttachment(
    aid: '2155919',
    filename: 'QQ截图.png',
    path: '202610/13/154803pzzyvpddgdljlzjh.png',
    baseUrl: 'https://img.stage1st.com/forum/',
    isImage: true,
    attachImg: true,
    sizeLabel: '99.34 KB',
  );

  group('PostAttachment', () {
    test('parses map keyed by aid', () {
      final map = PostAttachment.parseMap({
        '2155919': {
          'aid': '2155919',
          'filename': 'QQ截图.png',
          'attachment': '202610/13/154803.png',
          'url': 'https://img.stage1st.com/forum/',
          'isimage': '1',
          'attachimg': '1',
          'attachsize': '99.34 KB',
          'width': '371',
          'height': '482',
        },
      });
      final attachment = map['2155919']!;
      expect(
        attachment.imageUrl,
        'https://img.stage1st.com/forum/202610/13/154803.png',
      );
      expect(attachment.isRenderable, isTrue);
      expect(attachment.width, 371);
      expect(attachment.height, 482);
    });

    test('tolerates empty array (no attachments)', () {
      expect(PostAttachment.parseMap(const []), isEmpty);
      expect(PostAttachment.parseMap(null), isEmpty);
    });

    test('accepts absolute path without base url', () {
      const attachment = PostAttachment(
        aid: '1',
        path: 'https://img.stage1st.com/a.png',
      );
      expect(attachment.imageUrl, 'https://img.stage1st.com/a.png');
    });

    test('label falls back to aid when filename missing', () {
      const attachment = PostAttachment(aid: '42');
      expect(attachment.label, '附件 42');
    });
  });

  group('BbcodeParser attachments', () {
    test('[attach] renders image when metadata is available', () {
      final html = BbcodeParser.parse(
        '正文<br />\n[attach]2155919[/attach]<br />',
        attachments: const {'2155919': imageAttachment},
      );
      expect(
        html,
        contains(
          'data-full="https://img.stage1st.com/forum/202610/13/154803pzzyvpddgdljlzjh.png"',
        ),
      );
      expect(html, isNot(contains('[attach]')));
      expect(html, contains('正文'));
    });

    test('non-image attachment renders labelled placeholder', () {
      const zip = PostAttachment(
        aid: '900',
        filename: '素材.zip',
        path: '202610/13/abc.zip',
        baseUrl: 'https://img.stage1st.com/forum/',
        sizeLabel: '1.2 MB',
      );
      final html = BbcodeParser.parse(
        '[attach]900[/attach]',
        attachments: const {'900': zip},
      );
      expect(html, contains('附件：素材.zip（1.2 MB）'));
      expect(html, isNot(contains('src="')));
    });

    test('unknown aid keeps the raw tag', () {
      final html = BbcodeParser.parse(
        '[attach]123[/attach]',
        attachments: const {'999': imageAttachment},
      );
      expect(html, contains('[attach]123[/attach]'));
    });

    test('without attachments the tag is untouched', () {
      final html = BbcodeParser.parse('[attach]2155919[/attach]');
      expect(html, contains('[attach]2155919[/attach]'));
    });

    test('appends unreferenced image attachment below message body', () {
      final html = BbcodeParser.parse(
        '纯文字正文',
        attachments: const {'2155919': imageAttachment},
      );
      expect(html, contains('纯文字正文'));
      expect(
        html,
        contains(
          'data-full="https://img.stage1st.com/forum/202610/13/154803pzzyvpddgdljlzjh.png"',
        ),
      );
      expect(html.indexOf('纯文字正文'), lessThan(html.indexOf('post-image')));
    });

    test('appends unreferenced non-image attachment as placeholder', () {
      const zip = PostAttachment(
        aid: '900',
        filename: '素材.zip',
        path: '202610/13/abc.zip',
        baseUrl: 'https://img.stage1st.com/forum/',
        sizeLabel: '1.2 MB',
      );
      final html = BbcodeParser.parse(
        '正文无标签',
        attachments: const {'900': zip},
      );
      expect(html, contains('正文无标签'));
      expect(html, contains('附件：素材.zip（1.2 MB）'));
    });

    test(
        'does not duplicate referenced attachment when mixed with unreferenced',
        () {
      const secondImage = PostAttachment(
        aid: '2155920',
        filename: 'extra.png',
        path: '202610/13/extra.png',
        baseUrl: 'https://img.stage1st.com/forum/',
        isImage: true,
        attachImg: true,
      );
      final html = BbcodeParser.parse(
        '图一 [attach]2155919[/attach]',
        attachments: const {
          '2155919': imageAttachment,
          '2155920': secondImage,
        },
      );
      expect(
        RegExp('202610/13/154803pzzyvpddgdljlzjh\\.png').allMatches(html),
        hasLength(2), // data-preview + data-full once
      );
      expect(
        html,
        contains(
          'data-full="https://img.stage1st.com/forum/202610/13/extra.png"',
        ),
      );
    });

    test('renders unreferenced attachment even when message body is empty', () {
      final html = BbcodeParser.parse(
        '',
        attachments: const {'2155919': imageAttachment},
      );
      expect(
        html,
        contains(
          'data-full="https://img.stage1st.com/forum/202610/13/154803pzzyvpddgdljlzjh.png"',
        ),
      );
    });
  });

  group('Post.fromJson', () {
    test('reads attachments and attachment count from postlist entry', () {
      final post = Post.fromJson({
        'pid': '70365643',
        'message': '正文[attach]2155919[/attach]',
        'author': 'adw667',
        'authorid': '508776',
        'number': '2680',
        'dbdateline': '1791877683',
        'attachment': '2',
        'attachments': {
          '2155919': {
            'aid': '2155919',
            'filename': 'QQ截图.png',
            'attachment': '202610/13/154803.png',
            'url': 'https://img.stage1st.com/forum/',
            'isimage': '1',
          },
        },
      });
      expect(post.attachments, hasLength(1));
      expect(post.attachments['2155919']!.filename, 'QQ截图.png');
      expect(post.attachmentCount, 2);
      expect(post.floor, 2680);
    });

    test('reads attachment count when attachments metadata is null', () {
      final post = Post.fromJson({
        'pid': '1',
        'message': '纯文字首楼',
        'attachment': '2',
        'attachments': null,
      });
      expect(post.attachments, isEmpty);
      expect(post.attachmentCount, 2);
    });

    test('missing or invalid attachment count yields 0', () {
      expect(Post.fromJson({'pid': '1', 'message': 'x'}).attachmentCount, 0);
      expect(
        Post.fromJson({'pid': '1', 'message': 'x', 'attachment': '-1'})
            .attachmentCount,
        0,
      );
      expect(
        Post.fromJson({'pid': '1', 'message': 'x', 'attachment': 'abc'})
            .attachmentCount,
        0,
      );
    });

    test('missing attachments key yields empty map', () {
      final post = Post.fromJson({'pid': '1', 'message': 'x'});
      expect(post.attachments, isEmpty);
    });
  });
}
