import 'package:html/dom.dart';
import 'package:html/parser.dart' show parseFragment;
import '../config/constants.dart';
import '../models/emoticon_catalog.dart';
import '../models/post_attachment.dart';
import 'author_color_adapter.dart';
import 'html_optimizer.dart';
import 'post_image_index_counter.dart';
import 'post_image_urls.dart';

class BbcodeParser {
  static final _attachImgRe =
      RegExp(r'\[attachimg\](\d+)\[/attachimg\]', caseSensitive: false);
  static final _attachRe =
      RegExp(r'\[attach\](\d+)\[/attach\]', caseSensitive: false);

  static final _dataImageIndexRe = RegExp(r'data-image-index="(\d+)"');
  static final _postImageClassRe = RegExp(r'class="post-image"');

  static final _hexEntityRe = RegExp(r'&#x([0-9a-fA-F]+);');
  static final _decEntityRe = RegExp(r'&#(\d+);');
  static final _brTagRe = RegExp(r'<br\s*/?>', caseSensitive: false);
  static final _brNewlineRe = RegExp(r'<br/>\s*\r?\n');
  static final _excessBreaksRe = RegExp(r'(<br/>\s*|[\n\r]\s*){3,}');
  static final _trailingBreaksRe =
      RegExp(r'(?:\s*<br\s*/?>\s*)+$', caseSensitive: false);

  static final _bTagRe = RegExp(r'\[b\](.*?)\[/b\]', dotAll: true);
  static final _iTagRe = RegExp(r'\[i\](.*?)\[/i\]', dotAll: true);
  static final _uTagRe = RegExp(r'\[u\](.*?)\[/u\]', dotAll: true);
  static final _sTagRe = RegExp(r'\[s\](.*?)\[/s\]', dotAll: true);
  static final _urlAttrTagRe =
      RegExp(r'\[url=(.*?)\](.*?)\[/url\]', dotAll: true);
  static final _urlTagRe = RegExp(r'\[url\](.*?)\[/url\]', dotAll: true);
  static final _imgTagRe = RegExp(r'\[img\](.*?)\[/img\]', dotAll: true);
  static final _colorTagRe =
      RegExp(r'\[color=(.*?)\](.*?)\[/color\]', dotAll: true);
  static final _backcolorTagRe =
      RegExp(r'\[backcolor=(.*?)\](.*?)\[/backcolor\]', dotAll: true);
  static final _sizeTagRe =
      RegExp(r'\[size=(\d+)\](.*?)\[/size\]', dotAll: true);
  static final _quoteTagRe = RegExp(r'\[quote\](.*?)\[/quote\]', dotAll: true);
  static final _codeTagRe = RegExp(r'\[code\](.*?)\[/code\]', dotAll: true);
  static final _hideAttrTagRe =
      RegExp(r'\[hide=(\d+)\](.*?)\[/hide\]', dotAll: true);
  static final _hideTagRe = RegExp(r'\[hide\](.*?)\[/hide\]', dotAll: true);
  static final _hrTagRe = RegExp(r'\[hr\]', caseSensitive: false);
  static final _emoticonCodeRe =
      RegExp(r'\[([facdgb]):(\d+)\]', caseSensitive: false);

  static final _doubleQuoteImgRe =
      RegExp(r'<img\s[^>]*src="([^"]*)"[^>]*/?>', caseSensitive: false);
  static final _singleQuoteImgRe =
      RegExp(r"<img\s[^>]*src='([^']*)'[^>]*/?>", caseSensitive: false);

  static final _dataPreviewRe = RegExp(r'data-preview="([^"]+)"');
  static final _imgSrcRe = RegExp(r'<img[^>]+src="([^"]+)"');
  static final _dataFullRe = RegExp(r'data-full="([^"]+)"');
  static final _htmlTagRe = RegExp(r'<[^>]*>');

  // Strip or flatten interactive/platform-view-triggering tags on ALL platforms.
  // flutter_html renders <input>/<button>/<textarea>/<select> etc. via PlatformView
  // on native, which causes lifecycle assertion crashes during fast list scrolling.
  // Media embeds (iframe/video/audio) are similarly unsafe in native list views.
  // Strategy: replace with their visible text content (if any), or remove entirely.
  static const _strippedTags = {
    'input',
    'button',
    'textarea',
    'select',
    'option',
    'optgroup',
    'form',
    'iframe',
    'video',
    'audio',
    'embed',
    'object',
    'source',
    'track',
  };

  static String parse(
    String input, {
    PostImageIndexCounter? imageIndexCounter,
    Map<String, PostAttachment> attachments = const {},
  }) {
    if (input.isEmpty && attachments.isEmpty) return '';

    var output = input;

    output = _preClean(output);
    if (attachments.isNotEmpty) {
      output = _resolveAttachments(output, attachments);
    }
    output = _convertBbcodeToHtml(output);
    output = _normalizeHtml(output, imageIndexCounter: imageIndexCounter);

    return output;
  }

  /// 把 `[attach]` / `[attachimg]` 换成图片或「附件：xxx」占位，
  /// 并把楼层 `attachments` 中未被正文引用的附件补出到正文末尾。
  ///
  /// Discuz 只在登录态把附件元数据放进 `postlist[].attachments`；正文仍是
  /// `[attach]aid[/attach]`，且上传后未点击「插入正文」的附件不会出现在正文里。
  /// 查不到的 aid 保留原文，避免整楼内容被吞。
  static String _resolveAttachments(
    String text,
    Map<String, PostAttachment> attachments,
  ) {
    final referencedAids = <String>{};

    String replace(String tag, Match m) {
      final aid = m.group(1)?.trim() ?? '';
      final attachment = attachments[aid];
      if (attachment == null) return m.group(0)!;
      referencedAids.add(aid);
      return _renderAttachmentHtml(
        attachment,
        forceImage: tag == 'attachimg',
      );
    }

    var output = text.replaceAllMapped(
      _attachImgRe,
      (m) => replace('attachimg', m),
    );
    if (output.contains('[')) {
      output = output.replaceAllMapped(
        _attachRe,
        (m) => replace('attach', m),
      );
    }

    final unreferencedHtml = <String>[
      for (final entry in attachments.entries)
        if (!referencedAids.contains(entry.key))
          _renderAttachmentHtml(entry.value),
    ];
    if (unreferencedHtml.isNotEmpty) {
      final appendix = unreferencedHtml.join('<br/>');
      output = output.trim().isEmpty ? appendix : '$output<br/>$appendix';
    }
    return output;
  }

  static String _renderAttachmentHtml(
    PostAttachment attachment, {
    bool forceImage = false,
  }) {
    final url = attachment.imageUrl;
    final asImage = forceImage || attachment.isRenderable;
    if (asImage && url.isNotEmpty) {
      return '<img src="${_escapeAttr(url)}" />';
    }
    return '<span class="attach-placeholder">附件：'
        '${_escapeHtml(attachment.label)}</span>';
  }

  static int countPostImages(String parsedHtml) {
    if (parsedHtml.contains('data-image-index="')) {
      var maxIndex = -1;
      for (final match in _dataImageIndexRe.allMatches(parsedHtml)) {
        final index = int.tryParse(match.group(1) ?? '') ?? -1;
        if (index > maxIndex) maxIndex = index;
      }
      if (maxIndex >= 0) return maxIndex + 1;
    }

    if (!parsedHtml.contains('class="post-image"')) return 0;
    return _postImageClassRe.allMatches(parsedHtml).length;
  }

  static String _preClean(String text) {
    var output = text;
    if (output.contains('&')) {
      output = output
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>')
          .replaceAll('&amp;', '&')
          .replaceAll('&nbsp;', ' ');

      if (output.contains('&#')) {
        if (output.contains('&#x')) {
          output = output.replaceAllMapped(
            _hexEntityRe,
            (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)),
          );
        }
        output = output.replaceAllMapped(
          _decEntityRe,
          (m) => String.fromCharCode(int.parse(m.group(1)!)),
        );
      }
    }

    if (output.contains('<')) {
      output = output.replaceAll(_brTagRe, '<br/>');
    }
    final hasBr = output.contains('<br/>');
    if (hasBr && output.contains('\n')) {
      output = output.replaceAll(_brNewlineRe, '<br/>');
    }
    if (hasBr || output.contains('\n') || output.contains('\r')) {
      output = output.replaceAll(_excessBreaksRe, '<br/><br/>');
    }
    // 去掉尾部空行：否则正文末尾会多出一整行留白（分享卡页脚前尤其明显）。
    if (hasBr) {
      output = output.replaceFirst(_trailingBreaksRe, '');
    }

    return output;
  }

  static String _convertBbcodeToHtml(String text) {
    var output = text;

    if (output.contains('[')) {
      if (output.contains('[b]')) {
        output = output.replaceAllMapped(
          _bTagRe,
          (m) => '<b>${m.group(1)}</b>',
        );
      }
      if (output.contains('[i]')) {
        output = output.replaceAllMapped(
          _iTagRe,
          (m) => '<i>${m.group(1)}</i>',
        );
      }
      if (output.contains('[u]')) {
        output = output.replaceAllMapped(
          _uTagRe,
          (m) => '<u>${m.group(1)}</u>',
        );
      }
      if (output.contains('[s]')) {
        output = output.replaceAllMapped(
          _sTagRe,
          (m) => '<s>${m.group(1)}</s>',
        );
      }

      if (output.contains('[url=')) {
        output = output.replaceAllMapped(
          _urlAttrTagRe,
          (m) => '<a href="${_escapeAttr(m.group(1)!)}">${m.group(2)}</a>',
        );
      }
      if (output.contains('[url]')) {
        output = output.replaceAllMapped(
          _urlTagRe,
          (m) {
            final href = _escapeAttr(m.group(1)!);
            return '<a href="$href">${m.group(1)}</a>';
          },
        );
      }

      if (output.contains('[img]')) {
        output = output.replaceAllMapped(
          _imgTagRe,
          (m) => '<img src="${_escapeAttr(m.group(1)!)}" />',
        );
      }

      if (output.contains('[color=')) {
        output = output.replaceAllMapped(
          _colorTagRe,
          (m) {
            final color = m.group(1)!.trim();
            final body = m.group(2)!;
            if (AuthorColorAdapter.parseCssColor(color) == null) return body;
            return '<span style="color:${_escapeAttr(color)}">$body</span>';
          },
        );
      }
      if (output.contains('[backcolor=')) {
        output = output.replaceAllMapped(
          _backcolorTagRe,
          (m) {
            final color = m.group(1)!.trim();
            final body = m.group(2)!;
            if (AuthorColorAdapter.parseCssColor(color) == null) return body;
            return '<span style="background-color:${_escapeAttr(color)}">$body</span>';
          },
        );
      }
      if (output.contains('[size=')) {
        output = output.replaceAllMapped(_sizeTagRe, (m) {
          final size = int.tryParse(m.group(1)!) ?? 14;
          return '<span style="font-size:${size.clamp(10, 24)}px">${m.group(2)}</span>';
        });
      }

      if (output.contains('[quote]')) {
        output = output.replaceAllMapped(
          _quoteTagRe,
          (m) => '<blockquote>${m.group(1)}</blockquote>',
        );
      }
      if (output.contains('[code]')) {
        output = output.replaceAllMapped(
          _codeTagRe,
          (m) => '<pre>${m.group(1)}</pre>',
        );
      }
      if (output.contains('[hide=')) {
        output = output.replaceAllMapped(
          _hideAttrTagRe,
          (m) => '<span class="hide-content">${m.group(2)}</span>',
        );
      }
      if (output.contains('[hide]')) {
        output = output.replaceAllMapped(
          _hideTagRe,
          (m) => '<span class="hide-content">${m.group(1)}</span>',
        );
      }

      if (output.contains('[')) {
        output = output.replaceAll(_hrTagRe, '<hr/>');
      }
    }

    output = output.trim();
    if (output.contains('\n')) {
      output = output.replaceAll('\n', '<br/>');
    }
    if (output.contains('[') && output.contains(':')) {
      output = output.replaceAllMapped(
        _emoticonCodeRe,
        (m) {
          final prefix = m.group(1)!.toLowerCase();
          final digits = m.group(2)!;
          return '<span class="emoticon" data-code="$prefix:$digits">[emoticon]</span>';
        },
      );
    }

    return output;
  }

  static String _normalizeHtml(
    String html, {
    PostImageIndexCounter? imageIndexCounter,
  }) {
    final fragment = parseFragment(html);

    _normalizeChildren(
      fragment,
      blockquoteDepth: 0,
      imageIndexCounter: imageIndexCounter,
    );

    // 扁平化合并连续相同属性的 HTML 标签，减少 DOM 节点数量
    HtmlOptimizer.flatten(fragment);

    var output = fragment.outerHtml;

    if (output.contains('<br>')) {
      output = output.replaceAll('<br>', '<br/>');
    }
    if (output.contains('<img') || output.contains('<IMG')) {
      output = _replaceImgTags(output, imageIndexCounter: imageIndexCounter);
    }

    return output;
  }

  /// Single recursive DOM traversal that handles `div.reply_wrap`, `h3.psth`,
  /// `div[id^="ratelog_"]`, form/media tag flattening, blockquote depth and
  /// `quote-header` extraction, `div.img`, and standalone `img` nodes in
  /// document order.
  static void _normalizeChildren(
    Node parent, {
    required int blockquoteDepth,
    PostImageIndexCounter? imageIndexCounter,
  }) {
    final children = parent.nodes;
    for (var i = 0; i < children.length;) {
      final node = children[i];
      if (node is! Element) {
        i++;
        continue;
      }

      final tag = node.localName;

      if (tag == 'div') {
        if (node.classes.contains('reply_wrap')) {
          final bq = Element.tag('blockquote');
          bq.attributes.addAll(node.attributes);
          while (node.nodes.isNotEmpty) {
            bq.append(node.nodes.first);
          }
          node.replaceWith(bq);
          _prepareBlockquote(bq, blockquoteDepth + 1);
          _normalizeChildren(
            bq,
            blockquoteDepth: blockquoteDepth + 1,
            imageIndexCounter: imageIndexCounter,
          );
          i++;
          continue;
        }
        final id = node.attributes['id'];
        if (id != null && id.startsWith('ratelog_')) {
          node.remove();
          continue;
        }
        if (node.classes.contains('img')) {
          final replacement = _replacementForImageBlock(
            node,
            imageIndexCounter: imageIndexCounter,
          );
          if (replacement != null) {
            node.replaceWith(replacement);
            i++;
            continue;
          }
        }
        if (node.nodes.isNotEmpty) {
          _normalizeChildren(
            node,
            blockquoteDepth: blockquoteDepth,
            imageIndexCounter: imageIndexCounter,
          );
        }
        i++;
        continue;
      }

      if (tag == 'h3' && node.classes.contains('psth')) {
        node.remove();
        continue;
      }

      if (tag != null && _strippedTags.contains(tag)) {
        final visibleText = node.text.trim();
        if (visibleText.isNotEmpty) {
          node.replaceWith(Text(visibleText));
          i++;
        } else {
          node.remove();
        }
        continue;
      }

      if (tag == 'blockquote') {
        _prepareBlockquote(node, blockquoteDepth + 1);
        _normalizeChildren(
          node,
          blockquoteDepth: blockquoteDepth + 1,
          imageIndexCounter: imageIndexCounter,
        );
        i++;
        continue;
      }

      if (tag == 'img') {
        final isAnchorParent = parent is Element && parent.localName == 'a';
        final href = isAnchorParent ? parent.attributes['href'] : null;
        final replacement = _replacementForImgElement(
          node,
          imageIndexCounter: imageIndexCounter,
          linkHref: href,
        );
        if (replacement == null) {
          i++;
          continue;
        }

        node.replaceWith(replacement);
        if (isAnchorParent) {
          if (_anchorWrapsOnly(parent, replacement)) {
            parent.replaceWith(replacement);
            // Parent anchor was replaced in grandparent; stop iterating it.
            return;
          } else {
            _liftOutOfAnchor(replacement, parent);
            // replacement was moved out of parent.nodes; keep i at same index.
            continue;
          }
        }
        i++;
        continue;
      }

      if (node.nodes.isNotEmpty) {
        _normalizeChildren(
          node,
          blockquoteDepth: blockquoteDepth,
          imageIndexCounter: imageIndexCounter,
        );
      }
      i++;
    }
  }

  static Element? _findFirstElementByTag(Element root, String tagName) {
    for (final node in root.nodes) {
      if (node is Element) {
        if (node.localName == tagName) return node;
        if (node.nodes.isNotEmpty) {
          final found = _findFirstElementByTag(node, tagName);
          if (found != null) return found;
        }
      }
    }
    return null;
  }

  static Element? _replacementForImageBlock(
    Element div, {
    PostImageIndexCounter? imageIndexCounter,
  }) {
    final img = _findFirstElementByTag(div, 'img');
    if (img == null) return null;
    final anchor = _findFirstElementByTag(div, 'a');
    return _replacementForImgElement(
      img,
      imageIndexCounter: imageIndexCounter,
      linkHref: anchor?.attributes['href'],
    );
  }

  static Element? _replacementForImgElement(
    Element img, {
    PostImageIndexCounter? imageIndexCounter,
    String? linkHref,
  }) {
    final src = img.attributes['src'] ?? '';
    if (src.isEmpty) return null;

    if (S1Constants.isEmoticon(src)) {
      return _emoticonSpan(src);
    }

    return _postImageSpan(
      PostImageUrls.resolve(src: src, linkHref: linkHref),
      imageIndexCounter: imageIndexCounter,
    );
  }

  /// Move [node] to immediately after [anchor] (same parentNode, including
  /// a DocumentFragment root).
  static void _liftOutOfAnchor(Element node, Element anchor) {
    final grandparent = anchor.parentNode;
    if (grandparent == null) return;
    final siblings = grandparent.nodes;
    final index = siblings.indexOf(anchor);
    final next =
        index >= 0 && index + 1 < siblings.length ? siblings[index + 1] : null;
    if (next != null) {
      grandparent.insertBefore(node, next);
    } else {
      grandparent.append(node);
    }
  }

  /// True when [anchor] only contains [kept] plus whitespace / `<br>`.
  static bool _anchorWrapsOnly(Element anchor, Element kept) {
    for (final node in anchor.nodes) {
      if (node is Text && node.text.trim().isNotEmpty) return false;
      if (node is Element) {
        if (identical(node, kept) || node.localName == 'br') continue;
        return false;
      }
    }
    return true;
  }

  static String _replaceImgTags(
    String html, {
    PostImageIndexCounter? imageIndexCounter,
  }) {
    var output = html;

    output = output.replaceAllMapped(
      _doubleQuoteImgRe,
      (m) {
        final src = m.group(1) ?? '';
        if (src.isEmpty) return m.group(0)!;
        if (S1Constants.isEmoticon(src)) {
          return _emoticonSpan(src).outerHtml;
        }
        return _postImageSpan(
          PostImageUrls.resolve(src: src),
          imageIndexCounter: imageIndexCounter,
        ).outerHtml;
      },
    );

    output = output.replaceAllMapped(
      _singleQuoteImgRe,
      (m) {
        final src = m.group(1) ?? '';
        if (src.isEmpty) return m.group(0)!;
        if (S1Constants.isEmoticon(src)) {
          return _emoticonSpan(src).outerHtml;
        }
        return _postImageSpan(
          PostImageUrls.resolve(src: src),
          imageIndexCounter: imageIndexCounter,
        ).outerHtml;
      },
    );

    return output;
  }

  static Element _emoticonSpan(String src) {
    final span = Element.tag('span');
    span.classes.add('emoticon');
    span.attributes['data-src'] = src;
    final item = EmoticonCatalog.fromSmileyUrl(src);
    if (item != null) {
      span.attributes['data-code'] = item.dataCode;
    }
    span.text = '[emoticon]';
    return span;
  }

  static Element _postImageSpan(
    PostImageUrls urls, {
    PostImageIndexCounter? imageIndexCounter,
  }) {
    final span = Element.tag('span');
    span.classes.add('post-image');
    span.attributes['data-preview'] = urls.previewUrl;
    span.attributes['data-full'] = urls.fullUrl;
    if (imageIndexCounter != null) {
      span.attributes['data-image-index'] =
          imageIndexCounter.assign().toString();
    }
    return span;
  }

  static List<String> extractImages(String html) {
    final previews =
        _dataPreviewRe.allMatches(html).map((m) => m.group(1)!).toList();
    if (previews.isNotEmpty) return previews;

    return _imgSrcRe.allMatches(html).map((m) => m.group(1)!).toList();
  }

  /// Preview + full URLs for share-card preload (deduped, stable order).
  static List<String> extractShareImageUrls(String html) {
    final urls = <String>{};
    urls.addAll(extractImages(html));
    for (final match in _dataFullRe.allMatches(html)) {
      urls.add(match.group(1)!);
    }
    return urls.toList();
  }

  static String stripTags(String html) {
    return html.replaceAll(_htmlTagRe, '');
  }

  /// HTML 属性值转义，防止 BBCode 参数打断属性引号。
  static String _escapeAttr(String value) {
    return value
        .replaceAll('&', '&amp;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&#39;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;');
  }

  /// HTML 文本节点转义。
  static String _escapeHtml(String value) {
    return value
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;');
  }

  static void _prepareBlockquote(Element bq, int depth) {
    bq.classes.add('quote-depth-$depth');

    Element? headerElement;
    String? authorText;
    String? href;

    final anchor = _findFirstElementByTag(bq, 'a');
    if (anchor != null &&
        (anchor.text.contains('发表于') ||
            (anchor.attributes['href']?.contains('mod=redirect') ?? false))) {
      headerElement = anchor;
      authorText = anchor.text.trim();
      href = anchor.attributes['href'];
    }

    if (headerElement == null) {
      final font = _findFirstElementByTag(bq, 'font');
      if (font != null && font.text.contains('发表于')) {
        headerElement = font;
        authorText = font.text.trim();
      }
    }

    if (headerElement != null) {
      var top = headerElement;
      while (top.parent != bq && top.parent != null) {
        top = top.parent!;
      }

      final header = Element.tag('quote-header')
        ..attributes['author'] = authorText ?? '引用'
        ..attributes['href'] = href ?? '';

      top.replaceWith(header);

      final parent = header.parent;
      if (parent != null) {
        final index = parent.nodes.indexOf(header);
        if (index != -1) {
          var nextIdx = index + 1;
          while (nextIdx < parent.nodes.length) {
            final nextNode = parent.nodes[nextIdx];
            if (nextNode is Text && nextNode.text.trim().isEmpty) {
              nextIdx++;
              continue;
            }
            if (nextNode is Element && nextNode.localName == 'br') {
              nextNode.remove();
            }
            break;
          }
        }
      }
    }
  }
}
