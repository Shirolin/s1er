import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../config/api_config.dart';
import '../config/app_icon_catalog.dart';
import '../config/constants.dart';
import '../models/poll.dart';
import '../models/post.dart';
import '../models/share_floor_data.dart';
import '../providers/image_bytes_provider.dart';
import '../providers/settings_provider.dart';
import '../providers/strip_styles_provider.dart';
import '../theme/app_theme.dart';
import '../utils/format_utils.dart';
import '../utils/poll_bar_color.dart';
import '../utils/post_image_index_counter.dart';
import '../utils/post_signature.dart';
import 'avatar_fallback.dart';
import 'bbcode_renderer.dart';
import 'force_show_images.dart';
import 'post_attachment_notice.dart';

/// Keys for full-card vs per-section capture (chunked stitch path).
class ShareCaptureKeys {
  ShareCaptureKeys({required int floorCount})
      : full = GlobalKey(),
        header = GlobalKey(),
        floors = List<GlobalKey>.generate(floorCount, (_) => GlobalKey()),
        footer = GlobalKey();

  final GlobalKey full;
  final GlobalKey header;
  final List<GlobalKey> floors;
  final GlobalKey footer;
}

/// Designed post card for sharing as an image (one or more floors).
///
/// Wraps content in [ForceShowImages]. Pass [captureKeys] for chunked capture,
/// or a lone [captureKey] / default key on the outer [RepaintBoundary].
class ShareCard extends StatelessWidget {
  ShareCard({
    super.key,
    required this.floors,
    this.threadSubject,
    this.poll,
    this.tid,
    this.showLogo = true,
    this.showQr = true,
    this.captureKeys,
    GlobalKey? captureKey,
  })  : assert(floors.isNotEmpty, 'ShareCard requires at least one floor'),
        _fallbackFullKey = captureKey ?? GlobalKey();

  /// Single-floor convenience (existing call sites / tests).
  ShareCard.single({
    super.key,
    required Post post,
    int? displayFloor,
    this.threadSubject,
    this.poll,
    this.tid,
    this.showLogo = true,
    this.showQr = true,
    this.captureKeys,
    GlobalKey? captureKey,
  })  : floors = [
          ShareFloorData(
            post: post,
            displayFloor: displayFloor ?? post.floor,
          ),
        ],
        _fallbackFullKey = captureKey ?? GlobalKey();

  final List<ShareFloorData> floors;
  final String? threadSubject;
  final ThreadPoll? poll;
  final String? tid;
  final bool showLogo;
  final bool showQr;
  final ShareCaptureKeys? captureKeys;
  final GlobalKey _fallbackFullKey;

  /// Logical layout width for the share card.
  static const double cardWidth = 600;

  /// Header launcher-icon size (logical px).
  static const double logoSize = 20;

  /// Footer QR outer size including quiet zone (logical px).
  static const double qrSize = 76;

  /// Quiet-zone inset inside [qrSize].
  static const double qrQuietZone = 6;

  /// Share-card body size (logical px).
  static const double shareBodySize = 18;

  /// Share-card author size (logical px), intentionally lighter than body.
  static const double shareAuthorSize = 16;

  /// Share-card metadata size (logical px). The card is often downscaled in
  /// chat apps, so time / floor text must not fall below this.
  static const double shareMetaSize = 14;

  /// Share-card footnote size (logical px) for trailing colophon & watermark.
  static const double shareFootnoteSize = 13;

  /// Unified vertical spacing around inline block images on share cards.
  static const EdgeInsets shareImageMargin = EdgeInsets.symmetric(vertical: 12);

  /// Vertical tonal gap height separating consecutive floors in multi-floor
  /// share cards (matches the M3 page-canvas gap between feed/post cards).
  static const double floorSeparatorHeight = 8;

  /// Forum URL encoded into the footer QR, or null when [tid] is empty.
  ///
  /// Prefers Discuz `findpost` when [pid] is set so a scan opens that floor.
  /// Multi-floor cards pass the first selected floor's pid.
  static String? threadUrlFor(String? tid, {String? pid}) {
    if (tid == null || tid.isEmpty) return null;
    if (pid != null && pid.isNotEmpty) {
      return ApiConfig.threadFindpostUrl(tid: tid, pid: pid);
    }
    return ApiConfig.threadBrowserUrl(tid: tid, page: 1);
  }

  GlobalKey get _fullKey => captureKeys?.full ?? _fallbackFullKey;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final baseTextTheme = Theme.of(context).textTheme;
    final textTheme = shareTextTheme(baseTextTheme);

    return MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: const TextScaler.linear(1.0),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(textTheme: textTheme),
        child: Builder(
          builder: (context) {
            return RepaintBoundary(
              key: _fullKey,
              child: SizedBox(
                width: cardWidth,
                child: Card(
                  elevation: 0,
                  clipBehavior: Clip.antiAlias,
                  color: S1Surface.card(scheme),
                  shape: const RoundedRectangleBorder(
                    borderRadius: S1Shape.medium,
                  ),
                  margin: EdgeInsets.zero,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ShareCardHeader(
                        captureKey: captureKeys?.header,
                        threadSubject: threadSubject,
                        showLogo: showLogo,
                      ),
                      for (var i = 0; i < floors.length; i++)
                        ShareFloorBlock(
                          captureKey: captureKeys != null &&
                                  i < captureKeys!.floors.length
                              ? captureKeys!.floors[i]
                              : null,
                          floor: floors[i],
                          poll: _pollForFloor(floors[i]),
                          showLeadingDivider: i > 0,
                        ),
                      ShareCardFooter(
                        captureKey: captureKeys?.footer,
                        tid: tid,
                        pid: floors.first.post.pid,
                        showQr: showQr,
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  ThreadPoll? _pollForFloor(ShareFloorData floor) {
    if (poll == null) return null;
    if (floor.displayFloor != 1) return null;
    return poll;
  }

  /// Scale the whole card type ramp from a larger body so hierarchy holds.
  static TextTheme shareTextTheme(TextTheme base) {
    const scale = shareBodySize / S1Typography.defaultBodySize;
    double scaled(double? size, double fallback) => (size ?? fallback) * scale;

    return base.copyWith(
      titleLarge: base.titleLarge?.copyWith(
        fontSize: scaled(base.titleLarge?.fontSize, 22),
      ),
      titleMedium: base.titleMedium?.copyWith(
        fontSize: shareAuthorSize,
      ),
      titleSmall: base.titleSmall?.copyWith(
        fontSize: shareBodySize,
      ),
      bodyLarge: base.bodyLarge?.copyWith(
        fontSize: scaled(base.bodyLarge?.fontSize, 16),
      ),
      bodyMedium: base.bodyMedium?.copyWith(
        fontSize: shareBodySize,
        height: S1Typography.readingLineHeight,
      ),
      bodySmall: base.bodySmall?.copyWith(
        fontSize: shareFootnoteSize,
      ),
      labelMedium: base.labelMedium?.copyWith(
        fontSize: shareMetaSize,
      ),
      labelSmall: base.labelSmall?.copyWith(
        fontSize: shareMetaSize,
      ),
    );
  }
}

/// Brand + optional thread title (once per card).
class ShareCardHeader extends StatelessWidget {
  const ShareCardHeader({
    super.key,
    this.captureKey,
    this.threadSubject,
    this.showLogo = true,
  });

  final GlobalKey? captureKey;
  final String? threadSubject;
  final bool showLogo;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    final hasSubject = threadSubject != null && threadSubject!.isNotEmpty;

    Widget content = Padding(
      padding: EdgeInsets.fromLTRB(
        24,
        hasSubject ? 22 : 20,
        24,
        hasSubject ? 6 : 0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (showLogo) ...[
                const _ShareCardHeaderLogo(),
                const SizedBox(width: 8),
              ],
              Text(
                'Stage1st',
                style: textTheme.labelMedium?.copyWith(
                  color: scheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          if (hasSubject) ...[
            const SizedBox(height: 8),
            Text(
              threadSubject!,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
                height: 1.3,
              ),
            ),
          ],
        ],
      ),
    );

    if (captureKey == null) return content;
    return RepaintBoundary(
      key: captureKey,
      child: ColoredBox(
        color: S1Surface.card(scheme),
        child: SizedBox(width: ShareCard.cardWidth, child: content),
      ),
    );
  }
}

class _ShareCardHeaderLogo extends ConsumerWidget {
  const _ShareCardHeaderLogo();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final iconId = ref.watch(settingsProvider.select((s) => s.appIcon));
    final logoAsset = AppIconCatalog.find(iconId)?.previewAsset ??
        AppIconCatalog.defaultVariant.previewAsset;

    return SizedBox(
      width: ShareCard.logoSize,
      height: ShareCard.logoSize,
      child: ClipRRect(
        borderRadius: S1Shape.extraSmall,
        child: Image.asset(
          logoAsset,
          width: ShareCard.logoSize,
          height: ShareCard.logoSize,
          fit: BoxFit.cover,
          filterQuality: FilterQuality.medium,
          errorBuilder: (context, error, stackTrace) => ColoredBox(
            color: scheme.surfaceContainerHighest,
          ),
        ),
      ),
    );
  }
}

/// Author row + BBCode body (+ optional poll for floor #1).
class ShareFloorBlock extends ConsumerWidget {
  const ShareFloorBlock({
    super.key,
    required this.floor,
    this.poll,
    this.captureKey,
    this.showLeadingDivider = false,
    this.inFloorSliceCapture = false,
    this.sliceScrollController,
    this.sliceViewportLogicalHeight,
  });

  final ShareFloorData floor;
  final ThreadPoll? poll;
  final GlobalKey? captureKey;
  final bool showLeadingDivider;
  final bool inFloorSliceCapture;
  final ScrollController? sliceScrollController;
  final double? sliceViewportLogicalHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final post = floor.post;
    final timeStr = formatDateTime(post.dateline);
    final imageIndexCounter = PostImageIndexCounter();
    final globalStrip = ref.watch(
      settingsProvider.select((s) => s.stripSpecialStyles),
    );
    final inSessionStrip = ref.watch(
      strippedStylePidsProvider.select(
        (pids) => pids.contains(post.pid),
      ),
    );
    final effectiveStrip = globalStrip || inSessionStrip;
    final extracted = PostSignature.extractForShare(post.message);
    final signature = extracted.signature;
    final textTheme = Theme.of(context).textTheme;

    final floorBody = Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _ShareAuthorRow(
            post: post,
            floor: floor.displayFloor,
            timeStr: timeStr,
          ),
          const SizedBox(height: 14),
          ForceShowImages(
            enabled: true,
            child: BbcodeRenderer(
              bbcode: extracted.body,
              attachments: post.attachments,
              imageIndexCounter: imageIndexCounter,
              imagesExpanded: true,
              stripSpecialStyles: effectiveStrip,
              // 导出图里没有可点击的引用跳转，别留一个假链接图标。
              quoteJumpEnabled: false,
              bodyFontSize: ShareCard.shareBodySize,
              imageMargin: ShareCard.shareImageMargin,
              blockImageAlignment: Alignment.centerLeft,
              showImageBorder: false,
              zeroBodyMargin: true,
            ),
          ),
          if (post.attachmentCount > 0 && post.attachments.isEmpty) ...[
            const SizedBox(height: 8),
            PostAttachmentNotice(attachmentCount: post.attachmentCount),
          ],
          if (signature != null) ...[
            const SizedBox(height: 12),
            Text(
              signature,
              style: textTheme.bodySmall?.copyWith(
                color:
                    scheme.onSurfaceVariant.withValues(alpha: S1Alpha.strong),
              ),
            ),
          ],
          if (poll != null) _SharePollView(poll: poll!),
        ],
      ),
    );

    final Widget content = showLeadingDivider
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: double.infinity,
                height: ShareCard.floorSeparatorHeight,
                child: ColoredBox(color: S1Surface.page(scheme)),
              ),
              floorBody,
            ],
          )
        : floorBody;

    if (captureKey == null) return content;

    if (inFloorSliceCapture &&
        sliceScrollController != null &&
        sliceViewportLogicalHeight != null) {
      return RepaintBoundary(
        key: captureKey,
        child: ColoredBox(
          color: S1Surface.card(scheme),
          child: SizedBox(
            width: ShareCard.cardWidth,
            height: sliceViewportLogicalHeight,
            child: SingleChildScrollView(
              controller: sliceScrollController,
              physics: const NeverScrollableScrollPhysics(),
              child: SizedBox(
                width: ShareCard.cardWidth,
                child: content,
              ),
            ),
          ),
        ),
      );
    }

    return RepaintBoundary(
      key: captureKey,
      child: ColoredBox(
        color: S1Surface.card(scheme),
        child: SizedBox(width: ShareCard.cardWidth, child: content),
      ),
    );
  }
}

/// Client attribution footer.
class ShareCardFooter extends StatelessWidget {
  const ShareCardFooter({
    super.key,
    this.captureKey,
    this.tid,
    this.pid,
    this.showQr = true,
  });

  final GlobalKey? captureKey;
  final String? tid;
  final String? pid;
  final bool showQr;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final threadUrl = showQr ? ShareCard.threadUrlFor(tid, pid: pid) : null;

    final mutedColor =
        scheme.onSurfaceVariant.withValues(alpha: S1Alpha.strong);
    final attributionText = Text(
      '来自 ${S1Constants.appName} 客户端',
      style: textTheme.bodySmall?.copyWith(
        color: mutedColor,
      ),
    );
    final attributionIcon = Icon(
      Icons.smartphone_outlined,
      size: 14,
      color: mutedColor,
    );

    final footerSurface = S1Surface.floatingControl(scheme);

    Widget content = ColoredBox(
      color: footerSurface,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: threadUrl == null
            ? Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  attributionIcon,
                  const SizedBox(width: 6),
                  attributionText,
                ],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        attributionIcon,
                        const SizedBox(width: 6),
                        Flexible(child: attributionText),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  _ShareThreadQr(
                    data: threadUrl,
                    isFloorLink: pid?.isNotEmpty == true,
                  ),
                ],
              ),
      ),
    );

    if (captureKey == null) return content;
    return RepaintBoundary(
      key: captureKey,
      child: SizedBox(width: ShareCard.cardWidth, child: content),
    );
  }
}

class _ShareThreadQr extends StatelessWidget {
  const _ShareThreadQr({
    required this.data,
    required this.isFloorLink,
  });

  final String data;
  final bool isFloorLink;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final background =
        isDark ? scheme.inverseSurface : scheme.surfaceContainerLowest;
    final foreground = isDark ? scheme.onInverseSurface : scheme.onSurface;

    final label = isFloorLink ? '楼层链接二维码' : '帖子链接二维码';

    return Semantics(
      container: true,
      label: label,
      child: DecoratedBox(
        key: ValueKey(data),
        decoration: BoxDecoration(
          borderRadius: S1Shape.extraSmall,
          color: background,
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: S1Alpha.half),
          ),
        ),
        child: ClipRRect(
          borderRadius: S1Shape.extraSmall,
          child: SizedBox(
            width: ShareCard.qrSize,
            height: ShareCard.qrSize,
            child: ExcludeSemantics(
              child: QrImageView(
                data: data,
                version: QrVersions.auto,
                size: ShareCard.qrSize,
                padding: const EdgeInsets.all(ShareCard.qrQuietZone),
                backgroundColor: background,
                gapless: true,
                errorCorrectionLevel: QrErrorCorrectLevel.M,
                eyeStyle: QrEyeStyle(
                  eyeShape: QrEyeShape.square,
                  color: foreground,
                ),
                dataModuleStyle: QrDataModuleStyle(
                  dataModuleShape: QrDataModuleShape.square,
                  color: foreground,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ShareAuthorRow extends StatelessWidget {
  const _ShareAuthorRow({
    required this.post,
    required this.floor,
    required this.timeStr,
  });

  final Post post;
  final int floor;
  final String timeStr;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final letter = post.author.isNotEmpty ? post.author[0] : '?';

    return Row(
      children: [
        _ShareCaptureAvatar(
          url: post.avatar,
          radius: 18,
          fallbackLetter: letter,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                post.author,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (timeStr.isNotEmpty)
                Text(
                  timeStr,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Badge(
          label: Text(
            '#$floor',
            style: textTheme.labelSmall?.copyWith(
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
}

/// Capture-safe avatar: [MemoryImage] from Dio bytes, or letter fallback.
class _ShareCaptureAvatar extends ConsumerWidget {
  const _ShareCaptureAvatar({
    required this.url,
    required this.radius,
    required this.fallbackLetter,
  });

  final String? url;
  final double radius;
  final String fallbackLetter;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final avatarUrl = url;
    if (avatarUrl == null || avatarUrl.isEmpty) {
      return AvatarFallbackLetter(radius: radius, letter: fallbackLetter);
    }

    final asyncBytes = ref.watch(imageBytesProvider(avatarUrl));
    return asyncBytes.when(
      data: (bytes) {
        if (bytes == null || bytes.isEmpty) {
          return AvatarFallbackLetter(radius: radius, letter: fallbackLetter);
        }
        return CircleAvatar(
          radius: radius,
          backgroundImage: MemoryImage(bytes),
        );
      },
      loading: () => AvatarFallbackLetter(
        radius: radius,
        letter: fallbackLetter,
      ),
      error: (_, __) => AvatarFallbackLetter(
        radius: radius,
        letter: fallbackLetter,
      ),
    );
  }
}

class _SharePollView extends StatelessWidget {
  const _SharePollView({required this.poll});

  final ThreadPoll poll;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Container(
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: S1Alpha.light),
        borderRadius: S1Shape.medium,
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.poll_outlined, size: 18, color: scheme.primary),
              const SizedBox(width: 6),
              Text(
                '投票',
                style: textTheme.titleSmall?.copyWith(
                  color: scheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              Text(
                poll.voteModeLabel,
                style: textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ...poll.options.map((option) => _buildOption(context, option)),
          const SizedBox(height: 8),
          Center(
            child: Text(
              '共 ${formatCount(poll.votersCount)} 人参与 · ${poll.remainTimeLabel}',
              style: textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOption(BuildContext context, PollOption option) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final showResults = poll.showResults;
    final barColor = pollBarColor(option.colorHex, scheme);
    final highlight = option.isUserVote;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: highlight
              ? scheme.primaryContainer.withValues(alpha: S1Alpha.light)
              : Colors.transparent,
          borderRadius: S1Shape.small,
          border: highlight
              ? Border.all(color: scheme.primary, width: 1.5)
              : Border.all(color: Colors.transparent),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (highlight)
                  Padding(
                    padding: const EdgeInsets.only(right: 6, top: 2),
                    child: Icon(
                      Icons.how_to_vote,
                      size: 18,
                      color: scheme.primary,
                    ),
                  ),
                Expanded(
                  child: Text(
                    option.text,
                    style: textTheme.bodyMedium?.copyWith(
                      fontWeight: highlight ? FontWeight.w600 : null,
                    ),
                  ),
                ),
                if (highlight)
                  Padding(
                    padding: const EdgeInsets.only(left: 8, top: 2),
                    child: Badge(
                      label: Text(
                        '我的投票',
                        style: textTheme.labelSmall?.copyWith(
                          color: scheme.onPrimaryContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      backgroundColor: scheme.primaryContainer,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 2,
                      ),
                    ),
                  ),
                if (showResults) ...[
                  const SizedBox(width: 8),
                  Text(
                    '${option.percent.toStringAsFixed(option.percent == option.percent.roundToDouble() ? 0 : 1)}%',
                    style: textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
            if (showResults) ...[
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: S1Shape.extraSmall,
                child: LinearProgressIndicator(
                  value: (option.percent / 100).clamp(0.0, 1.0),
                  minHeight: 6,
                  backgroundColor: scheme.surfaceContainerHighest,
                  valueColor: AlwaysStoppedAnimation<Color>(barColor),
                ),
              ),
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerRight,
                child: Text(
                  '${formatCount(option.votes)} 票',
                  style: textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
