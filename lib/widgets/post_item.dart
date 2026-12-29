import './s1_ink_well.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/list_density.dart';
import '../models/post.dart';
import '../providers/auth_provider.dart';
import '../providers/settings_provider.dart';
import '../providers/strip_styles_provider.dart';
import '../providers/thread_rate_logs_provider.dart';
import '../providers/user_profile_provider.dart';
import '../theme/app_theme.dart';
import '../theme/s1_haptics.dart';
import '../theme/s1_reading_card_style.dart';
import '../utils/banned_post_detector.dart';
import '../utils/compact_label.dart';
import '../utils/format_utils.dart';
import '../utils/post_image_index_counter.dart';
import '../utils/post_plain_text.dart';
import '../utils/quote_recovery_helper.dart';
import '../utils/s1_snack_bar.dart';
import 'bbcode_renderer.dart';
import 'post_action_menu.dart';
import 'post_attachment_notice.dart';
import 'rate_log_card.dart';
import 'user_profile_sheet.dart';
import 'web_avatar.dart';
import 's1_adaptive_sheet.dart';
import 's1_click_region.dart';

/// Spacing / layout tokens for [PostItem] chrome density (not body typography).
class PostItemDensityTokens {
  const PostItemDensityTokens({
    required this.cardMarginVertical,
    required this.cardPadding,
    required this.cardPaddingTop,
    required this.avatarRadius,
    required this.headerBodyGap,
    required this.inlineAuthorMeta,
    required this.narrowColumnGap,
    required this.headerActionExtent,
    required this.headerActionIconSize,
    required this.floorBadgePadding,
  });

  final double cardMarginVertical;

  /// 左右与底边内边距。
  final double cardPadding;

  /// 顶边内边距（可与 [cardPadding] 不同，用于光学对称）。
  final double cardPaddingTop;
  final double avatarRadius;

  /// 作者栏与正文之间的留白高度。
  final double headerBodyGap;
  final bool inlineAuthorMeta;
  final double narrowColumnGap;

  /// Header 右侧菜单按钮最小宽高（对齐头像直径）。
  final double headerActionExtent;
  final double headerActionIconSize;
  final EdgeInsetsGeometry floorBadgePadding;

  static const standard = PostItemDensityTokens(
    cardMarginVertical: 4,
    cardPadding: 12,
    cardPaddingTop: 12,
    avatarRadius: 16,
    headerBodyGap: 10,
    inlineAuthorMeta: false,
    narrowColumnGap: 8,
    headerActionExtent: 32,
    headerActionIconSize: 20,
    floorBadgePadding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
  );

  static const compact = PostItemDensityTokens(
    cardMarginVertical: 2,
    cardPadding: 6,
    // 顶边收紧、头部与正文间距紧凑：纠正「上松下紧」的光学偏差。
    cardPaddingTop: 4,
    avatarRadius: 16,
    headerBodyGap: 6,
    inlineAuthorMeta: true,
    narrowColumnGap: 4,
    headerActionExtent: 32,
    headerActionIconSize: 20,
    floorBadgePadding: EdgeInsets.symmetric(horizontal: 5, vertical: 1),
  );

  static PostItemDensityTokens forDensity(ListDensity density) {
    switch (density) {
      case ListDensity.compact:
        return compact;
      case ListDensity.standard:
        return standard;
    }
  }

  EdgeInsets get contentPadding => EdgeInsets.fromLTRB(
        cardPadding,
        cardPaddingTop,
        cardPadding,
        cardPadding,
      );

  BoxConstraints get headerActionConstraints => BoxConstraints(
        minWidth: headerActionExtent,
        minHeight: headerActionExtent,
      );
}

class PostItem extends ConsumerStatefulWidget {
  const PostItem({
    super.key,
    required this.post,
    this.allPosts,
    this.onRequestSearchAllPages,
    this.displayFloor,
    this.tid,
    this.onFilterByAuthor,
    this.onReply,
    this.onEdit,
    this.onRate,
    this.onViewRates,
    this.onAddToBlacklist,
    this.onReport,
    this.onShare,
    this.onMultiShare,
    this.isHighlighted = false,
    this.isShareSelected = false,
    this.shareSelectMode = false,
    this.onShareSelectToggle,
    this.currentPage,
    this.highlightQuery,
  });

  final Post post;
  final List<Post>? allPosts;
  final Future<QuoteRecoveryResult> Function(Post targetPost)?
      onRequestSearchAllPages;
  final int? displayFloor;
  final String? tid;
  final VoidCallback? onFilterByAuthor;
  final VoidCallback? onReply;
  final VoidCallback? onEdit;
  final VoidCallback? onRate;
  final VoidCallback? onViewRates;
  final VoidCallback? onAddToBlacklist;
  final VoidCallback? onReport;
  final VoidCallback? onShare;
  final VoidCallback? onMultiShare;
  final bool isHighlighted;
  final bool isShareSelected;
  final bool shareSelectMode;
  final VoidCallback? onShareSelectToggle;
  final int? currentPage;

  /// 本页搜索关键词；非空时正文 `<mark>` 高亮。
  final String? highlightQuery;
  @override
  ConsumerState<PostItem> createState() => _PostItemState();
}

class _PostItemState extends ConsumerState<PostItem>
    with AutomaticKeepAliveClientMixin {
  bool _imagesExpanded = false;
  late PostImageIndexCounter _imageIndexCounter;

  /// 保留已构建楼层，避免滚出视口后销毁 Html（链接密集楼层重建可达秒级）。
  /// 内存换流畅：优先不卡顿，长帖内存略涨可接受。
  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _imageIndexCounter = PostImageIndexCounter();
  }

  @override
  void didUpdateWidget(PostItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.post.pid != widget.post.pid) {
      _imageIndexCounter = PostImageIndexCounter();
      _imagesExpanded = false;
    }
  }

  void _showUserInfo(BuildContext context, WidgetRef ref) {
    final currentUid = ref.read(authStateProvider).user?.uid;
    final future = ref.read(userProfileProvider(widget.post.authorId).future);

    showUserProfileSheet(
      context,
      future: future,
      isSelf: currentUid != null && currentUid == widget.post.authorId,
      onFilterByAuthor: widget.onFilterByAuthor,
    );
  }

  /// 展开折叠图片：锁住当前滚动偏移，避免焦点迁移 / 高度突变把视口甩走。
  void _expandImages() {
    FocusManager.instance.primaryFocus?.unfocus();
    final position = Scrollable.maybeOf(context)?.position;
    final lockedPixels = position?.pixels;

    setState(() => _imagesExpanded = true);

    void restoreScroll() {
      if (!mounted || position == null || lockedPixels == null) return;
      if (!position.hasPixels || !position.hasContentDimensions) return;
      final target = lockedPixels.clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if ((position.pixels - target).abs() > 1) {
        position.jumpTo(target);
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      restoreScroll();
      // 焦点转移可能发生在首帧之后。
      WidgetsBinding.instance.addPostFrameCallback((_) => restoreScroll());
    });
  }

  bool _recoveredQuoteExpanded = false;
  bool _isSearchingCrossPage = false;
  QuoteRecoveryResult? _crossPageResult;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final scheme = Theme.of(context).colorScheme;
    final timeStr = formatDateTime(widget.post.dateline);
    final floor = widget.displayFloor ?? widget.post.floor;
    final isBanned = BannedPostDetector.isBanned(widget.post.message);
    final tokens = PostItemDensityTokens.forDensity(
      ref.watch(settingsProvider.select((s) => s.postListDensity)),
    );
    final compactListFullBleed = ref.watch(
      settingsProvider.select((s) => s.compactListFullBleed),
    );
    final globalStrip = ref.watch(
      settingsProvider.select((s) => s.stripSpecialStyles),
    );
    final inSessionStrip = ref.watch(
      strippedStylePidsProvider.select(
        (pids) => pids.contains(widget.post.pid),
      ),
    );
    final effectiveStrip = globalStrip || inSessionStrip;

    final selected = widget.shareSelectMode && widget.isShareSelected;
    final card = Card(
      margin: S1ReadingCardStyle.margin(
        context,
        enabled: compactListFullBleed,
        vertical: tokens.cardMarginVertical,
      ),
      elevation: 0,
      color: selected
          ? scheme.secondaryContainer.withValues(alpha: S1Alpha.half)
          : widget.isHighlighted
              ? scheme.primaryContainer.withValues(alpha: S1Alpha.half)
              : S1Surface.reading(scheme),
      shape: S1ReadingCardStyle.shape(
        context,
        enabled: compactListFullBleed,
        side: selected
            ? BorderSide(color: scheme.secondary, width: 1.5)
            : BorderSide.none,
      ),
      child: Padding(
        padding: tokens.contentPadding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildAuthorHeader(context, timeStr, floor, tokens, effectiveStrip),
            SizedBox(height: tokens.headerBodyGap),
            if (isBanned)
              _buildBannedPostSection(context, scheme)
            else ...[
              BbcodeRenderer(
                bbcode: widget.post.message,
                imageIndexCounter: _imageIndexCounter,
                attachments: widget.post.attachments,
                currentTid: widget.tid,
                imagesExpanded: _imagesExpanded,
                onExpandImages: _expandImages,
                selectable: false,
                highlightQuery: widget.highlightQuery,
                stripSpecialStyles: effectiveStrip,
              ),
              if (widget.post.attachmentCount > 0 &&
                  widget.post.attachments.isEmpty) ...[
                const SizedBox(height: 8),
                PostAttachmentNotice(
                  attachmentCount: widget.post.attachmentCount,
                ),
              ],
            ],
            if (widget.tid != null)
              _PostRateLogSection(
                tid: widget.tid!,
                pid: widget.post.pid,
              ),
          ],
        ),
      ),
    );

    if (!widget.shareSelectMode || widget.onShareSelectToggle == null) {
      return card;
    }

    return Semantics(
      selected: widget.isShareSelected,
      button: true,
      label: widget.isShareSelected ? '取消选中楼层' : '选中楼层',
      child: S1ClickRegion(
        excludeFromSemantics: true,
        onTap: widget.onShareSelectToggle,
        child: card,
      ),
    );
  }

  Future<void> _searchCrossPageQuotes() async {
    if (widget.onRequestSearchAllPages == null || _isSearchingCrossPage) return;
    setState(() => _isSearchingCrossPage = true);

    try {
      final res = await widget.onRequestSearchAllPages!(widget.post);
      if (!mounted) return;
      setState(() {
        _crossPageResult = res;
        if (res.hasQuotes) {
          _recoveredQuoteExpanded = true;
        } else {
          S1SnackBar.show(context, message: '全帖未搜索到其它用户的引用留痕');
        }
      });
    } catch (e) {
      if (mounted) {
        S1SnackBar.show(context, message: '跨页搜索引用失败');
      }
    } finally {
      if (mounted) {
        setState(() => _isSearchingCrossPage = false);
      }
    }
  }

  Widget _buildBannedPostSection(BuildContext context, ColorScheme scheme) {
    final textTheme = Theme.of(context).textTheme;

    final localResult = QuoteRecoveryHelper.findQuotesForPost(
      targetPost: widget.post,
      allPosts: widget.allPosts ?? const [],
    );

    final effectiveResult = _crossPageResult ?? localResult;
    final hasQuote = effectiveResult.hasQuotes;
    final firstQuote = effectiveResult.firstQuote;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: S1Alpha.half),
        borderRadius: S1Shape.medium,
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                hasQuote ? Icons.history_edu_outlined : Icons.block_outlined,
                size: 20,
                color: scheme.error,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '作者已被论坛封禁或删除',
                  style: textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            hasQuote ? '（从回复中提取到历史发言引用）' : '（服务端已自动屏蔽原始正文）',
            style: textTheme.bodySmall?.copyWith(
              color: scheme.outline,
            ),
          ),
          if (hasQuote && firstQuote != null) ...[
            const SizedBox(height: 10),
            if (!_recoveredQuoteExpanded)
              OutlinedButton.icon(
                onPressed: () {
                  setState(() => _recoveredQuoteExpanded = true);
                },
                icon: const Icon(Icons.format_quote, size: 18),
                label: Text('查看从 #${firstQuote.sourceFloor} 楼提取的引用发言'),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
              )
            else ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  borderRadius: S1Shape.small,
                  border: Border.all(
                    color: scheme.primary.withValues(alpha: S1Alpha.medium),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      firstQuote.recoveredText,
                      style: textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurface,
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Flexible(
                          child: Text(
                            '提示：以上内容提取自 #${firstQuote.sourceFloor} 楼 @${firstQuote.sourceAuthor} 的引用',
                            style: textTheme.labelSmall?.copyWith(
                              color: scheme.primary,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        S1InkWell(
                          onTap: () =>
                              setState(() => _recoveredQuoteExpanded = false),
                          child: Text(
                            '收起',
                            style: textTheme.labelSmall?.copyWith(
                              color: scheme.outline,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (effectiveResult.totalCount > 1) ...[
                const SizedBox(height: 4),
                Text(
                  '另有 ${effectiveResult.totalCount - 1} 条回复也引用了此发言',
                  style: textTheme.labelSmall?.copyWith(color: scheme.outline),
                ),
              ],
            ],
          ] else if (widget.onRequestSearchAllPages != null) ...[
            const SizedBox(height: 8),
            if (_isSearchingCrossPage)
              Row(
                children: [
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '正在跨页搜索全帖引用…',
                    style: textTheme.bodySmall?.copyWith(color: scheme.outline),
                  ),
                ],
              )
            else
              TextButton.icon(
                onPressed: _searchCrossPageQuotes,
                icon: const Icon(Icons.search, size: 16),
                label: const Text('跨页搜索全帖引用'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
              ),
          ],
        ],
      ),
    );
  }

  Future<void> _copyPostText(BuildContext context) async {
    final plain = PostPlainText.fromMessage(widget.post.message);
    await Clipboard.setData(ClipboardData(text: plain));
    if (!context.mounted) return;
    S1Haptics.light();
    S1SnackBar.show(context, message: '已复制');
  }

  /// 楼层菜单「去除 / 恢复特殊样式」：本楼优先，其次全局。
  void _toggleStripStyles(BuildContext context) {
    final pid = widget.post.pid;
    final session = ref.read(strippedStylePidsProvider.notifier);
    if (ref.read(settingsProvider).stripSpecialStyles) {
      // 因全局开关而剥离 → 恢复时关闭全局。
      ref.read(settingsProvider.notifier).setStripSpecialStyles(false);
      S1SnackBar.show(context, message: '已关闭全局去除样式');
    } else if (session.isStripped(pid)) {
      session.remove(pid);
      S1SnackBar.show(context, message: '已恢复本楼样式');
    } else {
      session.add(pid);
      S1SnackBar.showIfMounted(
        context,
        message: '已去除本楼特殊样式',
        actionLabel: '全局生效',
        onAction: _enableGlobalStrip,
      );
    }
  }

  /// SnackBar「全局生效」：打开全局开关并清空本楼会话集（避免状态堆积）。
  void _enableGlobalStrip() {
    ref.read(settingsProvider.notifier).setStripSpecialStyles(true);
    ref.read(strippedStylePidsProvider.notifier).clear();
  }

  void _showSelectTextSheet(BuildContext context, {required bool stripStyles}) {
    showS1FormSheet(
      context: context,
      builder: (context) {
        return S1AdaptiveSheetScaffold(
          title: '选择文字',
          prominentTitle: true,
          scrollable: true,
          maxHeightFactor: 0.72,
          children: [
            BbcodeRenderer(
              bbcode: widget.post.message,
              imageIndexCounter: PostImageIndexCounter(),
              attachments: widget.post.attachments,
              currentTid: widget.tid,
              imagesExpanded: true,
              selectable: true,
              highlightQuery: widget.highlightQuery,
              stripSpecialStyles: stripStyles,
            ),
          ],
        );
      },
    );
  }

  Widget _buildAuthorHeader(
    BuildContext context,
    String timeStr,
    int floor,
    PostItemDensityTokens tokens,
    bool effectiveStrip,
  ) {
    final canCopy = widget.post.message.trim().isNotEmpty;
    final scheme = Theme.of(context).colorScheme;

    if (widget.shareSelectMode) {
      return Row(
        children: [
          Icon(
            widget.isShareSelected
                ? Icons.check_box
                : Icons.check_box_outline_blank,
            color: widget.isShareSelected
                ? scheme.secondary
                : scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _authorDetails(
              context,
              timeStr,
              inline: tokens.inlineAuthorMeta,
            ),
          ),
          const SizedBox(width: 8),
          Badge(
            label: Text(
              '#$floor',
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: scheme.onSecondaryContainer,
                    fontWeight: FontWeight.w500,
                  ),
            ),
            backgroundColor: scheme.secondaryContainer,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          ),
        ],
      );
    }

    final menu = PostActionMenu(
      onFilterByAuthor: widget.onFilterByAuthor,
      onReply: widget.onReply,
      onShare: widget.onShare,
      onMultiShare: widget.onMultiShare,
      onSelectText: canCopy
          ? () => _showSelectTextSheet(context, stripStyles: effectiveStrip)
          : null,
      onCopyText: canCopy ? () => _copyPostText(context) : null,
      onToggleStripStyles: () => _toggleStripStyles(context),
      stripStylesEnabled: effectiveStrip,
      onEdit: widget.onEdit,
      onRate: widget.onRate,
      onViewRates: widget.onViewRates,
      onAddToBlacklist: widget.onAddToBlacklist,
      onReport: widget.onReport,
      iconButtonConstraints: tokens.headerActionConstraints,
      iconSize: tokens.headerActionIconSize,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );

    final avatar = Semantics(
      // container: 不加时该按钮配置会并入楼层所在的语义节点，
      // 读屏把整层正文都念成「查看 … 的资料」按钮的一部分。
      container: true,
      button: true,
      label: '查看 ${widget.post.author} 的资料',
      excludeSemantics: true,
      child: S1ClickRegion(
        excludeFromSemantics: true,
        onTap: () => _showUserInfo(context, ref),
        child: WebAvatar(
          url: widget.post.avatar,
          radius: tokens.avatarRadius,
          fallbackLetter:
              widget.post.author.isNotEmpty ? widget.post.author[0] : '?',
        ),
      ),
    );
    final authorDetails = _authorDetails(
      context,
      timeStr,
      inline: tokens.inlineAuthorMeta,
    );
    final actions = Wrap(
      spacing: 2,
      runSpacing: 2,
      children: [
        _FloorBadge(floor: floor, padding: tokens.floorBadgePadding),
        menu,
      ],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 220) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              avatar,
              SizedBox(height: tokens.narrowColumnGap),
              authorDetails,
              if (constraints.maxWidth >= 80) actions,
            ],
          );
        }

        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            avatar,
            const SizedBox(width: 8),
            Expanded(child: authorDetails),
            _FloorBadge(floor: floor, padding: tokens.floorBadgePadding),
            const SizedBox(width: 2),
            menu,
          ],
        );
      },
    );
  }

  Widget _authorDetails(
    BuildContext context,
    String timeStr, {
    required bool inline,
  }) {
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final nameStyle =
        textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600);
    final timeStyle = textTheme.labelSmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );

    if (inline) {
      return Text.rich(
        TextSpan(
          children: [
            TextSpan(text: widget.post.author, style: nameStyle),
            if (timeStr.isNotEmpty) ...[
              TextSpan(text: ' · ', style: timeStyle),
              TextSpan(text: timeStr, style: timeStyle),
            ],
          ],
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          widget.post.author,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: nameStyle,
        ),
        if (timeStr.isNotEmpty)
          Text(
            timeStr,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: timeStyle,
          ),
      ],
    );
  }
}

class _PostRateLogSection extends ConsumerStatefulWidget {
  const _PostRateLogSection({required this.tid, required this.pid});

  final String tid;
  final String pid;

  @override
  ConsumerState<_PostRateLogSection> createState() =>
      _PostRateLogSectionState();
}

class _PostRateLogSectionState extends ConsumerState<_PostRateLogSection> {
  Timer? _fetchDebounce;
  Timer? _retryTimer;

  @override
  void initState() {
    super.initState();
    // 只为本页标记过、且真正被构建（接近可见）的楼层拉取评分。
    // 300ms 防抖：快速划过/连续翻页的楼层不发请求，避免把 1 KB 小请求
    // 堆进全局限速队列，拖慢后续翻页 API。
    _fetchDebounce = Timer(const Duration(milliseconds: 300), _maybeFetch);
  }

  void _maybeFetch() {
    if (!mounted) return;
    final notifier = ref.read(threadRateLogsProvider(widget.tid).notifier);
    if (!notifier.isMarked(widget.pid)) return;
    unawaited(notifier.ensureRateLog(widget.pid));
    // 兜底路径（v1 降级页的整页 HTML）可能晚于首次构建返回：2 秒后再查一次，
    // 仍未命中就交给会话负缓存，不再重试。
    _retryTimer ??= Timer(const Duration(seconds: 2), () {
      if (!mounted) return;
      if (ref.read(rateLogProvider((widget.tid, widget.pid))) != null) return;
      unawaited(notifier.ensureRateLog(widget.pid));
    });
  }

  @override
  void dispose() {
    _fetchDebounce?.cancel();
    _retryTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rateLog = ref.watch(rateLogProvider((widget.tid, widget.pid)));
    if (rateLog == null || rateLog.isEmpty) {
      return const SizedBox.shrink();
    }
    return RateLogCard(tid: widget.tid, pid: widget.pid, rateLog: rateLog);
  }
}

/// 楼层号展示徽章（只读，非交互）。
class _FloorBadge extends StatelessWidget {
  const _FloorBadge({
    required this.floor,
    required this.padding,
  });

  final int floor;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Badge(
      label: CompactLabel.text(
        '#$floor',
        style: CompactLabel.style(
          context,
          base: textTheme.labelSmall,
          color: scheme.onSecondaryContainer,
          fontWeight: FontWeight.w500,
        ),
      ),
      backgroundColor: scheme.secondaryContainer,
      padding: padding,
    );
  }
}
