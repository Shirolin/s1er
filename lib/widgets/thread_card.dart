import './s1_ink_well.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../config/constants.dart';
import '../models/list_density.dart';
import '../models/thread.dart';
import '../providers/reading_history_provider.dart';
import '../providers/settings_provider.dart';
import '../theme/app_theme.dart';
import '../theme/s1_haptics.dart';
import '../theme/s1_reading_card_style.dart';
import '../models/thread_destination.dart';
import '../utils/compact_label.dart';
import '../utils/format_utils.dart';
import '../utils/thread_navigation.dart';
import 'page_picker_sheet.dart';

typedef ThreadOpenCallback = void Function(
  ThreadDestination destination, {
  int? resumePageHint,
});

/// `null` 表示取消筛选。
typedef ThreadTypeFilterCallback = void Function(String? typeId);

/// Spacing / layout tokens for [ThreadCard] density modes.
class ThreadCardDensityTokens {
  const ThreadCardDensityTokens({
    required this.cardMarginVertical,
    required this.cardPaddingVertical,
    required this.titleMetaGap,
    required this.titleMaxLines,
    required this.titleHeight,
    required this.progressTop,
    required this.inlineTag,
    required this.tagMaxChars,
    required this.showProgressBar,
    required this.showPageChip,
    required this.categoryChipVisualDensity,
    required this.categoryChipLabelPadding,
    required this.categoryFilterBarPadding,
    required this.tagPadding,
  });

  final double cardMarginVertical;
  final double cardPaddingVertical;
  final double titleMetaGap;
  final int titleMaxLines;
  final double titleHeight;
  final double progressTop;
  final bool inlineTag;

  /// Max category tag characters when [inlineTag]; null = no truncation.
  final int? tagMaxChars;

  /// Standard density: 2px reading progress bar under meta row.
  final bool showProgressBar;

  /// Meta-row page picker chip (compact hides to save horizontal space).
  final bool showPageChip;

  final VisualDensity categoryChipVisualDensity;
  final EdgeInsetsGeometry categoryChipLabelPadding;
  final EdgeInsets categoryFilterBarPadding;

  /// 卡片行内分类标签内边距（上下小于左右，贴合标题行高）。
  final EdgeInsetsGeometry tagPadding;

  static const standard = ThreadCardDensityTokens(
    cardMarginVertical: 5,
    cardPaddingVertical: 10,
    titleMetaGap: 11,
    titleMaxLines: 2,
    titleHeight: 1.4,
    progressTop: 6,
    inlineTag: true,
    tagMaxChars: 4,
    showProgressBar: true,
    showPageChip: true,
    categoryChipVisualDensity: VisualDensity(horizontal: -1, vertical: -2),
    categoryChipLabelPadding: EdgeInsets.symmetric(horizontal: 5),
    categoryFilterBarPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    tagPadding: EdgeInsets.symmetric(horizontal: 7, vertical: 2),
  );

  static const _compactCategoryChipVisualDensity =
      VisualDensity(horizontal: -2, vertical: -4);

  static const compact = ThreadCardDensityTokens(
    cardMarginVertical: 2,
    cardPaddingVertical: 8,
    titleMetaGap: 4,
    titleMaxLines: 1,
    titleHeight: 1.3,
    progressTop: 4,
    inlineTag: true,
    tagMaxChars: 4,
    showProgressBar: false,
    showPageChip: false,
    categoryChipVisualDensity: _compactCategoryChipVisualDensity,
    categoryChipLabelPadding: EdgeInsets.symmetric(horizontal: 4),
    categoryFilterBarPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    tagPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 1),
  );

  static ThreadCardDensityTokens forDensity(ListDensity density) {
    switch (density) {
      case ListDensity.compact:
        return compact;
      case ListDensity.standard:
        return standard;
    }
  }
}

/// 从当前用户的阅读历史列表中查出指定 tid 的记录（无则 null）。
class ThreadCard extends ConsumerWidget {
  const ThreadCard({
    super.key,
    required this.thread,
    this.userReadAccess,
    this.onOpenThread,
    this.onTypeFilter,
    this.selectedTypeId,
    this.selected = false,
  });
  final Thread thread;

  /// 当前账号的阅读权限上限（来自 `forumdisplay` `Variables.readaccess`）；
  /// 用于对照 `thread.readPerm` 区分「有权限」与「权限不足」（参考 S1-Next）。
  final int? userReadAccess;

  /// Overrides normal route navigation for the forum desktop detail pane.
  final ThreadOpenCallback? onOpenThread;

  /// 点击主题分类筛选；再点已选分类传 `null` 取消。
  final ThreadTypeFilterCallback? onTypeFilter;

  /// 与版块顶栏 [FilterChip] 同步的当前筛选 typeId。
  final String? selectedTypeId;
  final bool selected;

  int _calcTotalPages(
    int replies, {
    int perPage = S1Constants.postsPerPageFallback,
  }) {
    return calcThreadTotalPages(replies, perPage: perPage);
  }

  /// 点击：按阅读记录解析目标页（续读 / 已读落末页 / 有新回复落新页）。
  void _handleTap(BuildContext context, WidgetRef ref) {
    S1Haptics.selection();
    if (onOpenThread != null) {
      final record = ref.read(readingRecordProvider(thread.tid));
      final targetPage = record?.resolveOpenPage(thread.replies);
      onOpenThread!(
        ResumeThread(thread.tid),
        resumePageHint:
            targetPage != null && targetPage > 1 ? targetPage : null,
      );
      return;
    }
    final record = ref.read(readingRecordProvider(thread.tid));
    context.push(
      buildThreadDetailPath(
        thread.tid,
        record: record,
        liveTotalReplies: thread.replies,
      ),
    );
  }

  void _showPageSheet(BuildContext context) {
    final totalPages = _calcTotalPages(thread.replies);
    if (totalPages <= 1) {
      if (onOpenThread != null) {
        onOpenThread!(ThreadPage(thread.tid, 1));
        return;
      }
      context.push(
        ThreadRouteCodec.encodePath(ThreadPage(thread.tid, 1)),
      );
      return;
    }

    const perPage = S1Constants.postsPerPageFallback;
    showPagePickerSheet(
      context: context,
      totalPages: totalPages,
      subtitle: thread.subject,
      pageItemLabelBuilder: (page) {
        final start = (page - 1) * perPage + 1;
        final end = page * perPage;
        return '第 $start - $end 楼';
      },
      onPageSelected: (page) {
        if (onOpenThread != null) {
          onOpenThread!(ThreadPage(thread.tid, page));
          return;
        }
        context.push(
          ThreadRouteCodec.encodePath(ThreadPage(thread.tid, page)),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final density = ref.watch(
      settingsProvider.select((s) => s.threadListDensity),
    );
    final compactListFullBleed = ref.watch(
      settingsProvider.select((s) => s.compactListFullBleed),
    );
    final tokens = ThreadCardDensityTokens.forDensity(density);
    final hasTag = thread.typeName != null && thread.typeName!.isNotEmpty;
    final isSticky = thread.isSticky;
    final readPerm = thread.readPerm;
    final lacksPermission =
        readPerm > 0 && userReadAccess != null && userReadAccess! < readPerm;
    final totalPages = _calcTotalPages(thread.replies);
    final onCardPrimary = selected
        ? scheme.onSecondaryContainer
        : isSticky
            ? scheme.onPrimaryContainer
            : scheme.onSurface;
    // 染底卡片上的次要文字不降透明度：11px 的 labelSmall 叠加 0.7 alpha
    // 后，暖沙浅色主题在 primaryContainer 上仅约 3.6:1，低于 4.5:1。
    final onCardSecondary = selected
        ? scheme.onSecondaryContainer
        : isSticky
            ? scheme.onPrimaryContainer
            : scheme.onSurfaceVariant;
    final effectiveTitleColor =
        lacksPermission ? onCardSecondary : onCardPrimary;
    final effectiveAuthorColor =
        lacksPermission ? onCardSecondary : onCardPrimary;
    final metaStyle = textTheme.labelSmall?.copyWith(
      color: onCardSecondary,
      height: 1.2,
    );
    final typeId = thread.typeId;
    final canFilterType =
        onTypeFilter != null && typeId != null && typeId.isNotEmpty;

    return Card(
      margin: S1ReadingCardStyle.margin(
        context,
        enabled: compactListFullBleed,
        vertical: tokens.cardMarginVertical,
      ),
      elevation: 0,
      shadowColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      color: selected
          ? scheme.secondaryContainer
          : isSticky
              ? scheme.primaryContainer
              : S1Surface.reading(scheme),
      shape: S1ReadingCardStyle.shape(
        context,
        enabled: compactListFullBleed,
      ),
      clipBehavior: Clip.antiAlias,
      child: S1InkWell(
        onTap: () => _handleTap(context, ref),
        borderRadius: S1ReadingCardStyle.inkBorderRadius(
          context,
          enabled: compactListFullBleed,
        ),
        // 旧外层 Semantics(label: subject) 与 InkWell 自身的按钮节点重复，
        // 读屏会把标题念两遍；这里只保留选中态，标签交给子节点合并。
        child: Semantics(
          selected: selected,
          button: true,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 12,
              vertical: tokens.cardPaddingVertical,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _TitleLine(
                  subject: thread.subject,
                  isSticky: isSticky,
                  lacksPermission: lacksPermission,
                  hasTag: hasTag,
                  tagName: thread.typeName,
                  typeId: typeId,
                  selectedTypeId: selectedTypeId,
                  onTypeFilter: canFilterType ? onTypeFilter : null,
                  isOnTintedCard: isSticky || selected,
                  titleColor: effectiveTitleColor,
                  pinColor: onCardSecondary,
                  scheme: scheme,
                  textTheme: textTheme,
                  tokens: tokens,
                ),
                SizedBox(height: tokens.titleMetaGap),
                _MetaLine(
                  author: thread.author,
                  time: formatTimeAgo(thread.dateline),
                  readPerm: readPerm,
                  lacksPermission: lacksPermission,
                  views: formatCount(thread.views),
                  replyCount: thread.replies,
                  totalPages: totalPages,
                  metaStyle: metaStyle,
                  scheme: scheme,
                  authorColor: effectiveAuthorColor,
                  secondaryColor: onCardSecondary,
                  showPageChip: tokens.showPageChip,
                  onPageTap: tokens.showPageChip && totalPages > 1
                      ? () => _showPageSheet(context)
                      : null,
                  tid: thread.tid,
                  liveTotalReplies: thread.replies,
                ),
                if (tokens.showProgressBar)
                  _ReadingProgressBar(
                    tid: thread.tid,
                    liveTotalReplies: thread.replies,
                    progressTop: tokens.progressTop,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════
//  阅读进度：标准密度 2px 细条（文案已并入 meta 回复数）
// ═══════════════════════════════════════════════════════════

class _ReadingProgressBar extends ConsumerWidget {
  const _ReadingProgressBar({
    required this.tid,
    required this.liveTotalReplies,
    required this.progressTop,
  });
  final String tid;
  final int liveTotalReplies;
  final double progressTop;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final record = ref.watch(readingRecordProvider(tid));
    if (record == null || record.progressAt(liveTotalReplies) <= 0) {
      return const SizedBox.shrink();
    }

    final scheme = Theme.of(context).colorScheme;
    final isFinished = record.isFinishedAt(liveTotalReplies);
    if (isFinished) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: EdgeInsets.only(top: progressTop),
      child: ExcludeSemantics(
        child: ClipRRect(
          borderRadius: S1Shape.extraSmall,
          child: LinearProgressIndicator(
            value: record.progressAt(liveTotalReplies),
            minHeight: 2,
            backgroundColor: scheme.surfaceContainerHighest,
            valueColor: AlwaysStoppedAnimation<Color>(
              scheme.primary.withValues(alpha: S1Alpha.strong),
            ),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════
//  标题行：[置顶图标] [分类标签] 标题文字
// ═══════════════════════════════════════════════════════════

class _TitleLine extends StatelessWidget {
  const _TitleLine({
    required this.subject,
    required this.isSticky,
    required this.lacksPermission,
    required this.hasTag,
    required this.tagName,
    required this.typeId,
    required this.selectedTypeId,
    required this.onTypeFilter,
    required this.isOnTintedCard,
    required this.titleColor,
    required this.pinColor,
    required this.scheme,
    required this.textTheme,
    required this.tokens,
  });
  final String subject;
  final bool isSticky;
  final bool lacksPermission;
  final bool hasTag;
  final String? tagName;
  final String? typeId;
  final String? selectedTypeId;
  final ThreadTypeFilterCallback? onTypeFilter;
  final bool isOnTintedCard;
  final Color titleColor;
  final Color pinColor;
  final ColorScheme scheme;
  final TextTheme textTheme;
  final ThreadCardDensityTokens tokens;

  @override
  Widget build(BuildContext context) {
    final title = Text(
      subject,
      style: textTheme.titleSmall?.copyWith(
        color: titleColor,
        height: tokens.titleHeight,
        fontWeight: isSticky ? FontWeight.bold : null,
      ),
      maxLines: tokens.titleMaxLines,
      overflow: TextOverflow.ellipsis,
    );

    final leadingIcon = isSticky
        ? Semantics(
            label: '置顶',
            child: Icon(Icons.push_pin, size: 13, color: pinColor),
          )
        : lacksPermission
            ? ExcludeSemantics(
                child: Icon(Icons.lock_outline, size: 13, color: pinColor),
              )
            : null;

    final fullTagName = tagName ?? '';
    final displayTag =
        hasTag ? _truncateTagLabel(fullTagName, tokens.tagMaxChars) : null;

    final tag = hasTag && displayTag != null
        ? _CategoryTag(
            label: displayTag,
            fullLabel: fullTagName,
            typeId: typeId,
            selected: typeId != null && selectedTypeId == typeId,
            onTypeFilter: onTypeFilter,
            isOnTintedCard: isOnTintedCard,
            lowEmphasis: tokens.titleMaxLines > 1,
            padding: tokens.tagPadding,
            scheme: scheme,
          )
        : null;

    final firstLineHeight =
        (textTheme.titleSmall?.fontSize ?? 14) * tokens.titleHeight;

    if (tokens.inlineTag) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (leadingIcon != null) ...[
            Padding(
              padding: EdgeInsets.only(
                top: (tokens.titleHeight * 14 - 13) / 2,
              ),
              child: leadingIcon,
            ),
            const SizedBox(width: 4),
          ],
          Expanded(child: title),
          if (tag != null) ...[
            const SizedBox(width: 6),
            SizedBox(
              height: firstLineHeight,
              child: Center(child: tag),
            ),
          ],
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (tag != null) ...[
          tag,
          const SizedBox(height: 4),
        ],
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (leadingIcon != null) ...[
              Padding(
                padding: EdgeInsets.only(
                  top: (tokens.titleHeight * 14 - 13) / 2,
                ),
                child: leadingIcon,
              ),
              const SizedBox(width: 4),
            ],
            Expanded(child: title),
          ],
        ),
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════
//  信息行：作者 · 时间                               浏览 回复 [页数]
//
//  左侧 Flexible（可压缩，靠左）
//  右侧 统计信息与页码（靠右）
// ═══════════════════════════════════════════════════════════

class _MetaLine extends StatelessWidget {
  const _MetaLine({
    required this.author,
    required this.time,
    required this.readPerm,
    required this.lacksPermission,
    required this.views,
    required this.replyCount,
    required this.totalPages,
    required this.metaStyle,
    required this.scheme,
    required this.authorColor,
    required this.secondaryColor,
    required this.tid,
    required this.liveTotalReplies,
    required this.showPageChip,
    this.onPageTap,
  });
  final String author;
  final String time;
  final int readPerm;
  final bool lacksPermission;
  final String views;
  final int replyCount;
  final int totalPages;
  final TextStyle? metaStyle;
  final ColorScheme scheme;
  final Color authorColor;
  final Color secondaryColor;
  final VoidCallback? onPageTap;
  final String tid;
  final int liveTotalReplies;
  final bool showPageChip;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Flexible(
          child: Text.rich(
            TextSpan(
              style: metaStyle,
              children: [
                TextSpan(
                  text: author,
                  style: metaStyle?.copyWith(
                    fontWeight: FontWeight.w500,
                    color: authorColor,
                  ),
                ),
                if (time.isNotEmpty) ...[
                  const TextSpan(text: ' · '),
                  TextSpan(
                    text: time,
                    style: metaStyle?.copyWith(
                      color: secondaryColor,
                    ),
                  ),
                ],
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (readPerm > 0) ...[
                  _MetaStat(
                    icon: lacksPermission
                        ? Icons.lock_outline
                        : Icons.lock_open_outlined,
                    value: '$readPerm',
                    color: lacksPermission ? scheme.error : secondaryColor,
                    textStyle: lacksPermission
                        ? metaStyle?.copyWith(
                            color: scheme.error,
                            fontWeight: FontWeight.w500,
                          )
                        : metaStyle,
                    semanticLabel: lacksPermission
                        ? '需要阅读权限 $readPerm，当前权限不足'
                        : '阅读权限 $readPerm',
                  ),
                  const SizedBox(width: 8),
                ],
                _MetaStat(
                  icon: Icons.visibility_outlined,
                  value: views,
                  color: secondaryColor,
                  textStyle: metaStyle,
                  semanticLabel: '浏览 $views',
                ),
                const SizedBox(width: 8),
                _ReplyMetaStat(
                  replyCount: replyCount,
                  tid: tid,
                  liveTotalReplies: liveTotalReplies,
                  color: secondaryColor,
                  textStyle: metaStyle,
                  scheme: scheme,
                ),
                if (showPageChip && totalPages > 1 && onPageTap != null) ...[
                  const SizedBox(width: 8),
                  _PageCountButton(
                    label: '$totalPages页',
                    color: secondaryColor,
                    textStyle: metaStyle,
                    scheme: scheme,
                    onPressed: onPageTap!,
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 弱 Action：透底 + 淡描边，与分类标签同强调级，但不走 ChipTheme（避免实心填充）。
class _PageCountButton extends StatelessWidget {
  const _PageCountButton({
    required this.label,
    required this.color,
    required this.textStyle,
    required this.scheme,
    required this.onPressed,
  });

  final String label;
  final Color color;
  final TextStyle? textStyle;
  final ColorScheme scheme;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    const shape = S1Shape.chipShape;
    return Semantics(
      button: true,
      label: '$label，选择页码',
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        shape: shape,
        child: S1InkWell(
          onTap: onPressed,
          customBorder: shape,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: ShapeDecoration(
              shape: shape.copyWith(
                side: BorderSide(
                  color: scheme.outline.withValues(alpha: S1Alpha.subtle),
                ),
              ),
            ),
            child: CompactLabel.text(
              label,
              style: CompactLabel.style(
                context,
                base: textStyle,
                color: color,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ReplyMetaStat extends ConsumerWidget {
  const _ReplyMetaStat({
    required this.replyCount,
    required this.tid,
    required this.liveTotalReplies,
    required this.color,
    required this.textStyle,
    required this.scheme,
  });

  final int replyCount;
  final String tid;
  final int liveTotalReplies;
  final Color color;
  final TextStyle? textStyle;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final record = ref.watch(readingRecordProvider(tid));
    final base = formatFullCount(replyCount);
    final progress = record?.progressAt(liveTotalReplies) ?? 0;
    final isFinished = record != null && record.isFinishedAt(liveTotalReplies);

    final readingState = record == null || progress <= 0
        ? ''
        : isFinished
            ? '，已读'
            : '，读到第 ${record.lastReadFloor} 楼';

    return Semantics(
      label: '回复 $base$readingState',
      child: ExcludeSemantics(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Transform.translate(
              offset: const Offset(0, 0.5),
              child: Icon(Icons.chat_bubble_outline, size: 12, color: color),
            ),
            const SizedBox(width: 2),
            CompactLabel.text(
              base,
              style: CompactLabel.style(
                context,
                base: textStyle,
                color: color,
              ),
            ),
            if (record != null && progress > 0) ...[
              const SizedBox(width: 4),
              _ReadingStateBadge(
                isFinished: isFinished,
                lastReadFloor: record.lastReadFloor,
                textStyle: textStyle,
                scheme: scheme,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 阅读进度角标：与回复数分列，避免 `19,001#18980` 连成一片。
class _ReadingStateBadge extends StatelessWidget {
  const _ReadingStateBadge({
    required this.isFinished,
    required this.lastReadFloor,
    required this.textStyle,
    required this.scheme,
  });

  final bool isFinished;
  final int lastReadFloor;
  final TextStyle? textStyle;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    if (isFinished) {
      return Badge(
        label: CompactLabel.text(
          '已读',
          style: CompactLabel.style(
            context,
            base: textStyle,
            color: scheme.onSurfaceVariant,
            fontWeight: FontWeight.w500,
          ),
        ),
        backgroundColor: scheme.surfaceContainerHighest,
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      );
    }

    return Badge(
      label: CompactLabel.text(
        '#${formatFullCount(lastReadFloor)}',
        style: CompactLabel.style(
          context,
          base: textStyle,
          color: scheme.onPrimaryContainer,
          fontWeight: FontWeight.w600,
        ),
      ),
      backgroundColor: scheme.primaryContainer,
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
    );
  }
}

class _MetaStat extends StatelessWidget {
  const _MetaStat({
    required this.icon,
    required this.value,
    required this.color,
    required this.textStyle,
    required this.semanticLabel,
  });

  final IconData icon;
  final String value;
  final Color color;
  final TextStyle? textStyle;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: semanticLabel,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 2),
          CompactLabel.text(
            value,
            style: CompactLabel.style(
              context,
              base: textStyle,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════
//  分类标签（胶囊轻量标签，贴合单行标题高度）
// ═══════════════════════════════════════════════════════════

String _truncateTagLabel(String label, int? maxChars) {
  if (maxChars == null || label.length <= maxChars) return label;
  return label.substring(0, maxChars);
}

class _CategoryTag extends StatelessWidget {
  const _CategoryTag({
    required this.label,
    required this.fullLabel,
    required this.typeId,
    required this.selected,
    required this.onTypeFilter,
    required this.isOnTintedCard,
    required this.lowEmphasis,
    required this.padding,
    required this.scheme,
  });
  final String label;
  final String fullLabel;
  final String? typeId;
  final bool selected;
  final ThreadTypeFilterCallback? onTypeFilter;
  final bool isOnTintedCard;
  final bool lowEmphasis;
  final EdgeInsetsGeometry padding;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    final textColor = selected
        ? scheme.onSecondaryContainer
        : lowEmphasis
            ? scheme.onSurfaceVariant
            : scheme.onSurface;
    final labelStyle = CompactLabel.style(
      context,
      fontWeight: lowEmphasis ? FontWeight.w500 : FontWeight.w600,
      color: textColor,
    );

    if (onTypeFilter != null && typeId != null) {
      final chipBg = selected
          ? scheme.secondaryContainer
          : lowEmphasis
              ? scheme.surfaceContainerHigh
              : isOnTintedCard
                  ? S1Surface.card(scheme)
                  : scheme.surfaceContainerHighest;

      final shape = StadiumBorder(
        side: selected
            ? BorderSide.none
            : BorderSide(
                color: scheme.outline.withValues(alpha: S1Alpha.subtle),
              ),
      );
      final chip = Material(
        color: chipBg,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: S1InkWell(
          customBorder: shape,
          onTap: () {
            S1Haptics.selection();
            onTypeFilter!(selected ? null : typeId);
          },
          child: Padding(
            padding: padding,
            child: CompactLabel.text(label, style: labelStyle),
          ),
        ),
      );
      // 显式保留完整分类名语义，并说明点按行为（筛选 / 取消筛选）。
      final labeledChip = Semantics(
        button: true,
        selected: selected,
        label: selected ? '分类 $fullLabel，已筛选' : '分类 $fullLabel，筛选',
        excludeSemantics: true,
        child: chip,
      );
      if (fullLabel != label) {
        return Tooltip(
          message: fullLabel,
          excludeFromSemantics: true,
          child: labeledChip,
        );
      }
      return labeledChip;
    }

    return Semantics(
      label: '分类 $fullLabel',
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: scheme.surfaceContainerHighest,
          shape: const StadiumBorder(),
        ),
        child: Padding(
          padding: padding,
          child: CompactLabel.text(
            label,
            style: CompactLabel.style(
              context,
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}
