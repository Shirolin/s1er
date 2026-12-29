import './s1_ink_well.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_html/flutter_html.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import '../config/constants.dart';
import '../config/env_config.dart';
import '../models/emoticon_catalog.dart';
import '../models/post_attachment.dart';
import '../providers/settings_provider.dart';
import '../theme/app_theme.dart';
import '../utils/author_color_cache.dart';
import '../utils/author_style_stripper.dart';
import '../utils/format_utils.dart';
import '../utils/post_body_cache.dart';
import '../utils/bbcode_parser.dart';
import '../utils/post_image_index_counter.dart';
import '../utils/post_image_urls.dart';
import '../utils/internal_navigation.dart';
import '../utils/page_search.dart';
import '../utils/post_link_resolver.dart';
import '../utils/quote_jump.dart';
import '../utils/bbcode_profile_log.dart';
import 'emoticon_widget.dart';
import 'force_show_images.dart';
import 'html_clickable_anchor_extension.dart';
import 'image_viewer.dart';
import 'scroll_pointer_gate.dart';
import '../models/thread_destination.dart';
import '../utils/thread_navigation.dart';
import '../theme/s1_mouse_cursors.dart';

final _anchorTag = RegExp(r'<a\s', caseSensitive: false);
final _leadingBreaksRe = RegExp(r'^(\s|<br\s*/?>)+', caseSensitive: false);
final _trailingBreaksRe = RegExp(r'(\s|<br\s*/?>)+$', caseSensitive: false);
final _quoteHeaderRe = RegExp(r'^(.*?)\s*发表于\s*(.*)$');
final _htmlTagRe = RegExp(r'<[^>]*>');

T _profiledBbcode<T>(
  String tag,
  T Function() run, {
  String Function(T value)? detail,
}) {
  if (!EnvConfig.bbcodeProfile) return run();
  final sw = Stopwatch()..start();
  final value = run();
  sw.stop();
  final ms = sw.elapsedMicroseconds / 1000;
  final extra = detail?.call(value);
  logBbcodeProfile(
    '[bbcode-profile] $tag ${ms.toStringAsFixed(1)}ms'
    '${extra == null || extra.isEmpty ? '' : ' $extra'}',
  );
  return value;
}

int _countAnchors(String html) => _anchorTag.allMatches(html).length;

String _unescapeHtml(String s) {
  return s
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'");
}

class BbcodeRenderer extends ConsumerWidget {
  const BbcodeRenderer({
    super.key,
    required this.bbcode,
    required this.imageIndexCounter,
    this.quoteDepth = 0,
    this.currentTid,
    this.imagesExpanded = false,
    this.onExpandImages,
    this.selectable = true,
    this.highlightQuery,
    this.stripSpecialStyles = false,
    this.attachments = const {},
    this.quoteJumpEnabled = true,
    this.bodyFontSize,
    this.imageMargin,
    this.blockImageAlignment = Alignment.center,
    this.showImageBorder = true,
    this.zeroBodyMargin = false,
  });

  final String bbcode;
  final PostImageIndexCounter imageIndexCounter;
  final int quoteDepth;
  final String? currentTid;
  final bool imagesExpanded;
  final VoidCallback? onExpandImages;

  /// 楼层附件表（aid → 元数据）；正文 `[attach]` / `[attachimg]` 依赖它还原地址。
  final Map<String, PostAttachment> attachments;

  /// 顶层是否包 [SelectionArea]。Dialog / 路由切换首帧易触发
  /// `!debugNeedsLayout`（Flutter #125065），预览等浮层应关。
  final bool selectable;

  /// 非空时在 HTML 文本节点中用 `<mark>` 高亮匹配词（本页搜索）。
  final String? highlightQuery;

  /// 为 true 时剥离作者特殊样式（字色 / 底色 / 字号）并跳过色适配；
  /// 由调用方按「全局开关 OR 本楼会话标记」计算后传入。
  final bool stripSpecialStyles;

  /// 为 false 时引用头不显示跳转图标、不响应点击（分享卡等静态导出）。
  final bool quoteJumpEnabled;

  /// 覆盖正文字号（如分享卡使用 `ShareCard.shareBodySize`）；默认 null 走
  /// [S1Typography.defaultBodySize]。
  final double? bodyFontSize;

  /// 覆盖块级图片外边距（默认 `EdgeInsets.symmetric(vertical: 8)`）。
  final EdgeInsetsGeometry? imageMargin;

  /// 块级图片在内容栏内的对齐方式（默认居中；分享卡左对齐正文边缘）。
  final AlignmentGeometry blockImageAlignment;

  /// 为 false 时省略块级图片 1px 描边（分享卡去框用）。
  final bool showImageBorder;

  /// 为 true 时清零 `flutter_html` 默认 `body` 8px 外边距，使正文与外层左边界严格对齐。
  final bool zeroBodyMargin;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (bbcode.isEmpty && attachments.isEmpty) return const SizedBox.shrink();

    // Top-level only: nested QuoteBlock shares this counter and must continue
    // assigning after the parent's non-quote segments in the same frame.
    if (quoteDepth == 0) {
      imageIndexCounter.reset();
    }

    // Subscribe to theme updates so memoized HTML blocks rebuild on theme change.
    Theme.of(context).colorScheme;

    final isForce = ForceShowImages.of(context);
    final showImages = isForce
        ? true
        : ref.watch(
            settingsProvider.select((s) => s.showImages),
          );
    final maxImagesPerPost = isForce
        ? 0
        : ref.watch(
            settingsProvider.select((s) => s.maxImagesPerPost),
          );
    final effectiveImagesExpanded = isForce ? true : imagesExpanded;
    final deferImages = !isForce;

    final widgets = _buildParts(
      context,
      bbcode,
      showImages: showImages,
      maxImagesPerPost: maxImagesPerPost,
      deferImages: deferImages,
      effectiveImagesExpanded: effectiveImagesExpanded,
    );
    final totalImages = imageIndexCounter.assignedCount;
    final maxVal = maxImagesPerPost;
    final hiddenCount =
        (!effectiveImagesExpanded && maxVal > 0 && totalImages > maxVal)
            ? totalImages - maxVal
            : 0;

    // Expand chip only on the post root — nested quote renderers share the
    // counter and must not emit a second CTA. Placed outside SelectionArea so
    // pointer taps do not trigger SelectableRegion focus/ensureVisible scroll
    // jumps while remaining keyboard-focusable via Tab.
    Widget? expandChip;
    if (quoteDepth == 0 &&
        hiddenCount > 0 &&
        showImages &&
        onExpandImages != null) {
      expandChip = Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Center(
          child: ActionChip(
            mouseCursor: S1MouseCursors.clickable,
            avatar: Icon(
              Icons.image_outlined,
              size: 18,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            label: Text('还有 $hiddenCount 张图片，点击展开'),
            onPressed: onExpandImages,
          ),
        ),
      );
    }

    Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: widgets,
    );
    // 仅顶层包 SelectionArea，避免引用区内嵌再包一层切断选区。
    if (quoteDepth == 0 && selectable) {
      content = SelectionArea(child: content);
    }
    if (expandChip == null) return content;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [content, expandChip],
    );
  }

  List<Widget> _buildParts(
    BuildContext context,
    String text, {
    required bool showImages,
    required int maxImagesPerPost,
    bool deferImages = true,
    bool effectiveImagesExpanded = false,
  }) {
    final widgets = <Widget>[];

    final cleanedText = text
        .replaceFirst(_leadingBreaksRe, '')
        .replaceFirst(_trailingBreaksRe, '');

    if (cleanedText.trim().isNotEmpty ||
        (quoteDepth == 0 && attachments.isNotEmpty)) {
      final html = _parseSegmentHtml(
        cleanedText,
        showImages: showImages,
        maxImagesPerPost: maxImagesPerPost,
      );
      widgets.add(
        _MemoizedHtmlBlock(
          html: html,
          showImages: showImages,
          maxImagesPerPost: maxImagesPerPost,
          imagesExpanded: effectiveImagesExpanded,
          imageIndexCounter: imageIndexCounter,
          onExpandImages: onExpandImages,
          deferImages: deferImages,
          currentTid: currentTid,
          highlightQuery: highlightQuery,
          stripSpecialStyles: stripSpecialStyles,
          quoteJumpEnabled: quoteJumpEnabled,
          bodyFontSize: bodyFontSize,
          imageMargin: imageMargin,
          blockImageAlignment: blockImageAlignment,
          showImageBorder: showImageBorder,
          zeroBodyMargin: zeroBodyMargin,
        ),
      );
    }

    return widgets;
  }

  String _parseSegmentHtml(
    String cleanedText, {
    required bool showImages,
    required int maxImagesPerPost,
  }) {
    final result = PostBodyCache.htmlFor(
      key: PostBodyCacheKey(
        message: cleanedText,
        showImages: showImages,
        maxImagesPerPost: maxImagesPerPost,
        quoteDepth: quoteDepth,
        attachmentsSignature: _attachmentsSignature,
      ),
      build: () => _profiledBbcode(
        'parse',
        () => BbcodeParser.parse(
          cleanedText,
          imageIndexCounter: imageIndexCounter,
          attachments: attachments,
        ),
        detail: (value) =>
            'cache-miss links=${_countAnchors(value)} len=${value.length}',
      ),
    );
    // 缓存命中时解析未执行，图片 index 分配副作用需重放，使嵌套引用段落的
    // 计数连续；未命中时 parse 已就地赋值，不可重复推进。
    if (result.wasCached) {
      _advanceImageIndexFromHtml(result.html);
    }
    return result.html;
  }

  void _advanceImageIndexFromHtml(String html) {
    final count = BbcodeParser.countPostImages(html);
    for (var i = 0; i < count; i++) {
      imageIndexCounter.assign();
    }
  }

  /// 附件表参与解析结果，必须进缓存键；按 aid 排序后压成短签名。
  String get _attachmentsSignature {
    if (attachments.isEmpty) return '';
    final aids = attachments.keys.toList()..sort();
    return aids.map((aid) {
      final a = attachments[aid]!;
      return '$aid:${a.imageUrl}:${a.label}:${a.isRenderable ? 1 : 0}';
    }).join('|');
  }
}

class _MemoizedHtmlBlock extends StatefulWidget {
  const _MemoizedHtmlBlock({
    required this.html,
    required this.showImages,
    required this.maxImagesPerPost,
    required this.imagesExpanded,
    required this.imageIndexCounter,
    this.onExpandImages,
    this.deferImages = true,
    this.currentTid,
    this.highlightQuery,
    this.stripSpecialStyles = false,
    this.quoteJumpEnabled = true,
    this.bodyFontSize,
    this.imageMargin,
    this.blockImageAlignment = Alignment.center,
    this.showImageBorder = true,
    this.zeroBodyMargin = false,
  });

  final String html;
  final bool showImages;
  final int maxImagesPerPost;
  final bool imagesExpanded;
  final PostImageIndexCounter imageIndexCounter;
  final VoidCallback? onExpandImages;
  final bool deferImages;
  final String? currentTid;
  final String? highlightQuery;
  final bool stripSpecialStyles;
  final bool quoteJumpEnabled;
  final double? bodyFontSize;
  final EdgeInsetsGeometry? imageMargin;
  final AlignmentGeometry blockImageAlignment;
  final bool showImageBorder;
  final bool zeroBodyMargin;
  @override
  State<_MemoizedHtmlBlock> createState() => _MemoizedHtmlBlockState();
}

class _MemoizedHtmlBlockState extends State<_MemoizedHtmlBlock> {
  late String _cachedHtml;
  late bool _cachedShowImages;
  late int _cachedMaxImages;
  late bool _cachedImagesExpanded;
  int? _cachedThemeToken;
  Widget? _cachedWidget;
  late final Key _htmlKey;

  String? _cachedHighlightQuery;
  late bool _cachedStripSpecialStyles;

  @override
  void initState() {
    super.initState();
    _htmlKey = UniqueKey();
    _cachedHtml = widget.html;
    _cachedShowImages = widget.showImages;
    _cachedMaxImages = widget.maxImagesPerPost;
    _cachedImagesExpanded = widget.imagesExpanded;
    _cachedHighlightQuery = widget.highlightQuery;
    _cachedStripSpecialStyles = widget.stripSpecialStyles;
  }

  @override
  void didUpdateWidget(_MemoizedHtmlBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.html != _cachedHtml ||
        widget.showImages != _cachedShowImages ||
        widget.maxImagesPerPost != _cachedMaxImages ||
        widget.imagesExpanded != _cachedImagesExpanded ||
        widget.highlightQuery != _cachedHighlightQuery ||
        widget.stripSpecialStyles != _cachedStripSpecialStyles ||
        widget.quoteJumpEnabled != oldWidget.quoteJumpEnabled ||
        widget.bodyFontSize != oldWidget.bodyFontSize ||
        widget.imageMargin != oldWidget.imageMargin ||
        widget.blockImageAlignment != oldWidget.blockImageAlignment ||
        widget.showImageBorder != oldWidget.showImageBorder ||
        widget.zeroBodyMargin != oldWidget.zeroBodyMargin) {
      _cachedHtml = widget.html;
      _cachedShowImages = widget.showImages;
      _cachedMaxImages = widget.maxImagesPerPost;
      _cachedImagesExpanded = widget.imagesExpanded;
      _cachedHighlightQuery = widget.highlightQuery;
      _cachedStripSpecialStyles = widget.stripSpecialStyles;
      _cachedWidget = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final themeToken = Object.hash(
      scheme.brightness,
      scheme.primary,
      scheme.onSurface,
      scheme.surface,
      scheme.surfaceContainerHighest,
      scheme.tertiaryContainer,
      scheme.onTertiaryContainer,
    );
    if (themeToken != _cachedThemeToken) {
      _cachedThemeToken = themeToken;
      _cachedWidget = null;
    }
    // 仅在真正重建 Html 时打点；memo hit 不打，避免刷屏。
    _cachedWidget ??= _buildHtml(context);
    return ScrollAwareIgnorePointer(child: _cachedWidget!);
  }

  Widget _buildHtml(BuildContext context) {
    final showImages = widget.showImages;
    final maxImagesPerPost = widget.maxImagesPerPost;
    final imagesExpanded = widget.imagesExpanded;

    final scheme = Theme.of(context).colorScheme;
    var html = widget.stripSpecialStyles
        ? AuthorStyleStripper.strip(widget.html)
        : AuthorColorCache.adapt(
            widget.html,
            scheme,
            _cachedThemeToken ?? 0,
          );
    final highlight = widget.highlightQuery;
    if (highlight != null && highlight.trim().isNotEmpty) {
      html = PageSearch.highlightHtml(html, highlight);
    }
    // flutter_html 的根节点不匹配 style map 里的 'body'（根样式直接取自
    // theme.textTheme.bodyMedium），因此正文样式挂在一个显式包裹的类上。
    html = '<div class="s1-body">$html</div>';
    final profileDetail = 'links=${_countAnchors(html)} len=${html.length}';
    final textTheme = Theme.of(context).textTheme;
    // 阅读正文取固定排版 token，不读 bodyMedium.fontSize（ADR 0011 决策 4）；
    // 分享卡等显式传入 [bodyFontSize] 时覆盖。
    final bodySize =
        widget.bodyFontSize ?? S1Typography.defaultBodySize.toDouble();
    final blockImageMargin =
        widget.imageMargin ?? const EdgeInsets.symmetric(vertical: 8);
    final codeSize = S1Typography.codeSize(textTheme);
    // 等宽族不能从 textTheme 取：桌面主题族已被钉成 CJK 无衬线，
    // `bodySmall.fontFamily ?? 'monospace'` 的 `??` 永不命中。
    final codeFallback = S1Fonts.monoFallback(textTheme.bodyMedium?.fontFamily);

    bool shouldShowPostImage(int index) {
      if (!showImages) return false;
      if (maxImagesPerPost <= 0 || imagesExpanded) return true;
      return index < maxImagesPerPost;
    }

    final style = {
      if (widget.zeroBodyMargin)
        'body': Style(
          margin: Margins.zero,
          padding: HtmlPaddings.zero,
        ),
      '.s1-body': Style(
        fontSize: FontSize(bodySize),
        lineHeight: const LineHeight(S1Typography.readingLineHeight),
        margin: Margins.zero,
        padding: HtmlPaddings.zero,
        color: scheme.onSurface,
        fontFamily: textTheme.bodyMedium?.fontFamily,
      ),
      'a': Style(
        color: scheme.primary,
        textDecoration: TextDecoration.none,
        fontWeight: FontWeight.w500,
      ),
      'b': Style(fontWeight: FontWeight.bold),
      'i': Style(fontStyle: FontStyle.italic),
      'u': Style(textDecoration: TextDecoration.underline),
      's': Style(textDecoration: TextDecoration.lineThrough),
      'pre': Style(
        backgroundColor: scheme.surfaceContainerHighest,
        padding: HtmlPaddings.all(12),
        margin: Margins.symmetric(vertical: 8),
        fontFamily: S1Fonts.monoFamily,
        fontFamilyFallback: codeFallback.isEmpty ? null : codeFallback,
        fontSize: FontSize(codeSize),
        display: Display.block,
      ),
      '.hide-content': Style(
        color: Colors.transparent,
        backgroundColor: scheme.outlineVariant,
      ),
      'blockquote': Style(
        margin: Margins.symmetric(vertical: 8),
        padding: HtmlPaddings.only(left: 12, top: 4, right: 12, bottom: 8),
        display: Display.block,
      ),
      '.quote-depth-1': Style(
        backgroundColor: scheme.surfaceContainer,
        border:
            Border(left: BorderSide(color: scheme.outlineVariant, width: 3)),
      ),
      '.quote-depth-2': Style(
        backgroundColor: scheme.surfaceContainerHigh,
        border: Border(left: BorderSide(color: scheme.primary, width: 3)),
      ),
      '.quote-depth-3': Style(
        backgroundColor: scheme.surfaceContainerHighest,
        border: Border(left: BorderSide(color: scheme.tertiary, width: 3)),
      ),
      'hr': Style(
        border: Border(
          bottom: BorderSide(color: scheme.outlineVariant, width: 0.8),
        ),
        margin: Margins.symmetric(vertical: 12),
      ),
      'ul': Style(padding: HtmlPaddings.only(left: 16)),
      'ol': Style(padding: HtmlPaddings.only(left: 16)),
      'li': Style(margin: Margins.only(bottom: 8)),
      'mark': Style(
        backgroundColor: scheme.tertiaryContainer,
        color: scheme.onTertiaryContainer,
      ),
    };
    final extensions = <HtmlExtension>[
      const HtmlClickableAnchorExtension(),
      MatcherExtension(
        matcher: (ctx) =>
            ctx.classes.contains('post-image') ||
            ctx.classes.contains('emoticon'),
        builder: (context) {
          final element = context.element;
          if (element == null) return const SizedBox.shrink();

          if (element.classes.contains('post-image')) {
            final preview =
                _unescapeHtml(element.attributes['data-preview'] ?? '');
            final full = _unescapeHtml(
              element.attributes['data-full'] ?? preview,
            );
            if (preview.isEmpty) return const SizedBox.shrink();

            final index = int.tryParse(
                  element.attributes['data-image-index'] ?? '',
                ) ??
                0;
            if (!shouldShowPostImage(index)) {
              return const SizedBox.shrink();
            }

            return ImageViewer(
              imageUrl: preview,
              fullImageUrl: full,
              showBorder: widget.showImageBorder,
              margin: blockImageMargin,
              deferUntilVisible: widget.deferImages,
              blockAlignment: widget.blockImageAlignment,
            );
          }

          final src = _unescapeHtml(element.attributes['data-src'] ?? '');
          final code = element.attributes['data-code'] ?? '';
          final fromUrl =
              src.isNotEmpty ? EmoticonCatalog.fromSmileyUrl(src) : null;
          final item = fromUrl ?? EmoticonCatalog.findByCode(code);
          if (item != null) {
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: EmoticonImage(item: item, size: 24),
            );
          }
          if (src.isNotEmpty) {
            return ExcludeSemantics(
              child: ImageViewer(
                imageUrl: src,
                isEmoticon: true,
                margin: const EdgeInsets.symmetric(horizontal: 2),
              ),
            );
          }
          return EmoticonWidget(code: code);
        },
      ),
      TagExtension(
        tagsToExtend: {'img'},
        builder: (context) {
          final src = _unescapeHtml(context.element?.attributes['src'] ?? '');
          if (src.isEmpty) return const SizedBox.shrink();

          if (S1Constants.isEmoticon(src)) {
            final item = EmoticonCatalog.fromSmileyUrl(src);
            if (item != null) {
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: EmoticonImage(item: item, size: 24),
              );
            }
            return ExcludeSemantics(
              child: ImageViewer(
                imageUrl: src,
                isEmoticon: true,
                margin: const EdgeInsets.symmetric(horizontal: 2),
              ),
            );
          }

          final urls = PostImageUrls.resolve(src: src);
          if (!shouldShowPostImage(0)) {
            return const SizedBox.shrink();
          }
          return ImageViewer(
            imageUrl: urls.previewUrl,
            fullImageUrl: urls.fullUrl,
            showBorder: widget.showImageBorder,
            margin: blockImageMargin,
            deferUntilVisible: widget.deferImages,
            blockAlignment: widget.blockImageAlignment,
          );
        },
      ),
      TagExtension(
        tagsToExtend: {'quote-header'},
        builder: (context) {
          final author = _unescapeHtml(context.attributes['author'] ?? '引用');
          final link = context.attributes['href'];

          final parsedLink =
              widget.quoteJumpEnabled && link != null && link.isNotEmpty
                  ? QuoteJumpParser.parsePostLink(
                      link,
                      fallbackTid: widget.currentTid,
                    )
                  : null;

          // 作者与「发表于 时间」拆开：作者名保持强调色，时间走次级色；
          // 源帖常写 `2026-11-7 16:44`，这里归一成与楼层时间一致的格式。
          final headerMatch = _quoteHeaderRe.firstMatch(author);
          final authorName = (headerMatch?.group(1)?.trim().isNotEmpty ?? false)
              ? headerMatch!.group(1)!.trim()
              : author;
          final rawTime = headerMatch?.group(2)?.trim() ?? '';
          final time = rawTime.isEmpty ? '' : formatLooseDateTime(rawTime);
          final headerStyle = textTheme.bodySmall;

          final header = Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Icon(
                  Icons.format_quote,
                  size: 15,
                  color: scheme.primary,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: authorName,
                          style: headerStyle?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: scheme.primary,
                          ),
                        ),
                        if (time.isNotEmpty)
                          TextSpan(
                            text: ' 发表于 $time',
                            style: headerStyle?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (parsedLink != null)
                  Icon(
                    Icons.open_in_new,
                    size: 13,
                    color: scheme.onSurfaceVariant,
                  ),
              ],
            ),
          );

          // 静态导出（分享卡）不保留点击语义与跳转图标。
          if (!widget.quoteJumpEnabled) return header;

          return Material(
            color: Colors.transparent,
            child: Semantics(
              button: parsedLink != null,
              label: parsedLink != null ? '跳转到引用帖子' : null,
              child: S1InkWell(
                borderRadius: S1Shape.small,
                onTap: parsedLink != null
                    ? () {
                        final destination = parsedLink.pid != null
                            ? ThreadPost(parsedLink.tid, parsedLink.pid!)
                            : ResumeThread(parsedLink.tid);
                        openInternalLocation(
                          context.buildContext!,
                          ThreadRouteCodec.encodePath(destination),
                        );
                      }
                    : null,
                child: header,
              ),
            ),
          );
        },
      ),
      if (kIsWeb) ...[
        TagExtension(
          tagsToExtend: {
            'iframe',
            'video',
            'audio',
            'embed',
            'object',
            'input',
            'button',
            'select',
            'textarea',
            'form',
            'option',
          },
          builder: (context) {
            final tag = context.elementName;
            final src =
                context.attributes['src'] ?? context.attributes['data'] ?? '';

            // 媒体类：显示跳转卡片
            if (const {'iframe', 'video', 'audio', 'embed', 'object'}
                .contains(tag)) {
              final isAudio = tag == 'audio';
              final label = isAudio ? '音频' : '视频/嵌入内容';
              final icon = isAudio ? Icons.audiotrack : Icons.video_library;

              return Card(
                margin: const EdgeInsets.symmetric(vertical: 8),
                elevation: 0,
                shape: RoundedRectangleBorder(
                  side: BorderSide(color: scheme.outlineVariant, width: 0.8),
                  borderRadius: S1Shape.small,
                ),
                child: ListTile(
                  leading: Icon(icon),
                  title: Text('$label（点击跳转播放/查看）'),
                  subtitle: src.isNotEmpty
                      ? Text(src, maxLines: 1, overflow: TextOverflow.ellipsis)
                      : null,
                  onTap: src.isNotEmpty
                      ? () {
                          // 与 onLinkTap 同口径：仅放行 http/https/mailto，
                          // javascript: 等伪协议直接忽略。
                          final uri = Uri.tryParse(src);
                          if (uri == null ||
                              !PostLinkResolver.isAllowedExternalUri(uri)) {
                            return;
                          }
                          unawaited(
                            launchUrl(
                              uri,
                              mode: LaunchMode.externalApplication,
                            ),
                          );
                        }
                      : null,
                ),
              );
            }

            // 表单输入框与按钮：用 Flutter 原生纯 Widget 模拟，绝对不使用 PlatformView (HtmlElementView)
            if (tag == 'input') {
              final type = context.attributes['type']?.toLowerCase() ?? 'text';
              if (type == 'checkbox' || type == 'radio') {
                return Icon(
                  type == 'checkbox'
                      ? Icons.check_box_outline_blank
                      : Icons.radio_button_off,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                );
              }
              final value = context.attributes['value'] ?? '';
              final placeholder = context.attributes['placeholder'] ?? '';
              return Container(
                margin: const EdgeInsets.symmetric(vertical: 4),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                decoration: BoxDecoration(
                  border: Border.all(color: scheme.outlineVariant),
                  borderRadius: S1Shape.small,
                ),
                child: Text(
                  value.isNotEmpty ? value : placeholder,
                  style: textTheme.bodyMedium?.copyWith(
                    color: value.isNotEmpty
                        ? scheme.onSurface
                        : scheme.onSurfaceVariant
                            .withValues(alpha: S1Alpha.half),
                  ),
                ),
              );
            }

            if (tag == 'button') {
              final text = context.innerHtml.replaceAll(_htmlTagRe, '');
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: OutlinedButton(
                  onPressed: null, // 只读展示，不提供交互
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  child: Text(text.isNotEmpty ? text : '按钮'),
                ),
              );
            }

            if (tag == 'textarea') {
              final value = context.innerHtml.replaceAll(_htmlTagRe, '');
              return Container(
                margin: const EdgeInsets.symmetric(vertical: 4),
                padding: const EdgeInsets.all(8),
                constraints: const BoxConstraints(minHeight: 60),
                decoration: BoxDecoration(
                  border: Border.all(color: scheme.outlineVariant),
                  borderRadius: S1Shape.small,
                ),
                child: Text(
                  value,
                  style: textTheme.bodyMedium,
                ),
              );
            }

            // 其他表单容器/选项标签：只透传内部文本，避免任何外部 platform 干扰
            return Text(
              context.innerHtml.replaceAll(_htmlTagRe, ''),
              style: textTheme.bodyMedium,
            );
          },
        ),
      ],
    ];

    void onLinkTap(String? url, _, __) {
      if (url == null) return;
      switch (PostLinkResolver.resolve(url)) {
        case InternalPostLink(:final location):
          openInternalLocation(context, location);
        case ExternalPostLink(:final uri):
          unawaited(launchUrl(uri, mode: LaunchMode.externalApplication));
        case InvalidPostLink():
          break;
      }
    }

    // profiling 开启时先量 DOM 解析，再用 fromElement 避免 Html 内再解析一次。
    if (EnvConfig.bbcodeProfile) {
      final documentElement = _profiledBbcode(
        'html-dom',
        () => HtmlParser.parseHTML(html),
        detail: (_) => profileDetail,
      );
      return _HtmlSubtreeProbe(
        detail: profileDetail,
        child: Html.fromElement(
          key: _htmlKey,
          documentElement: documentElement,
          style: style,
          onLinkTap: onLinkTap,
          extensions: extensions,
        ),
      );
    }

    return Html(
      key: _htmlKey,
      data: html,
      style: style,
      onLinkTap: onLinkTap,
      extensions: extensions,
    );
  }
}

/// 估算 Html 子树首次挂载成本（含 prepareTree / buildTree / 本帧 layout）。
/// 同帧多个楼层同时挂载时会互相叠加，慢滑单楼更准。
class _HtmlSubtreeProbe extends StatefulWidget {
  const _HtmlSubtreeProbe({
    required this.detail,
    required this.child,
  });

  final String detail;
  final Widget child;

  @override
  State<_HtmlSubtreeProbe> createState() => _HtmlSubtreeProbeState();
}

class _HtmlSubtreeProbeState extends State<_HtmlSubtreeProbe> {
  final Stopwatch _sw = Stopwatch();
  bool _logged = false;

  @override
  void initState() {
    super.initState();
    _sw.start();
  }

  @override
  Widget build(BuildContext context) {
    if (!_logged) {
      _logged = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_sw.isRunning) return;
        _sw.stop();
        final ms = _sw.elapsedMicroseconds / 1000;
        logBbcodeProfile(
          '[bbcode-profile] html-subtree ${ms.toStringAsFixed(1)}ms '
          '${widget.detail}',
        );
      });
    }
    return widget.child;
  }
}
