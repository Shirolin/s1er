import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../models/list_density.dart';
import '../../providers/esa_verification_provider.dart';
import '../../providers/reading_history_provider.dart';
import '../../providers/settings_provider.dart';
import '../../theme/app_theme.dart';
import '../../theme/s1_haptics.dart';
import '../../utils/esa_challenge.dart';
import '../../utils/s1_snack_bar.dart';
import 'settings_section_header.dart';

class BrowsingSettingsSection extends ConsumerWidget {
  const BrowsingSettingsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recordReadingHistory = ref.watch(
      settingsProvider.select((settings) => settings.recordReadingHistory),
    );
    final showRecentHistoryOnHome = ref.watch(
      settingsProvider.select((settings) => settings.showRecentHistoryOnHome),
    );
    final hapticsEnabled = ref.watch(
      settingsProvider.select((settings) => settings.hapticsEnabled),
    );
    final threadListDensity = ref.watch(
      settingsProvider.select((settings) => settings.threadListDensity),
    );
    final postListDensity = ref.watch(
      settingsProvider.select((settings) => settings.postListDensity),
    );
    final compactListFullBleed = ref.watch(
      settingsProvider.select((settings) => settings.compactListFullBleed),
    );
    final stripSpecialStyles = ref.watch(
      settingsProvider.select((settings) => settings.stripSpecialStyles),
    );
    final hideStickyThreads = ref.watch(
      settingsProvider.select((settings) => settings.hideStickyThreads),
    );
    final hiddenCount = ref.watch(
      settingsProvider.select((settings) => settings.hiddenForums.length),
    );
    final notifier = ref.read(settingsProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final subtitleStyle = textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );

    return Card(
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SettingsSectionHeader(title: '浏览行为'),
            const SizedBox(height: 8),
            SwitchListTile(
              secondary:
                  Icon(Icons.history_outlined, color: scheme.onSurfaceVariant),
              title: const Text('记录阅读历史'),
              subtitle: Text(
                '关闭后不再写入新的阅读进度与阅读历史。已有记录不会自动删除。',
                style: subtitleStyle,
              ),
              value: recordReadingHistory,
              onChanged: (value) {
                S1Haptics.selection();
                notifier.setRecordReadingHistory(value);
              },
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              shape: const RoundedRectangleBorder(
                borderRadius: S1Shape.small,
              ),
            ),
            SwitchListTile(
              secondary:
                  Icon(Icons.home_outlined, color: scheme.onSurfaceVariant),
              title: const Text('首页显示最近浏览'),
              subtitle: Text(
                '在首页显示最近 $kRecentHistoryPreviewCount 条阅读记录。',
                style: subtitleStyle,
              ),
              value: showRecentHistoryOnHome,
              onChanged: (value) {
                S1Haptics.selection();
                notifier.setShowRecentHistoryOnHome(value);
              },
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              shape: const RoundedRectangleBorder(
                borderRadius: S1Shape.small,
              ),
            ),
            SwitchListTile(
              secondary: Icon(
                Icons.vibration_outlined,
                color: scheme.onSurfaceVariant,
              ),
              title: const Text('交互震动'),
              subtitle: Text(
                '按钮、列表与确认等操作提供触感反馈。关闭开关时仍会震动一次。仅移动端有体感。',
                style: subtitleStyle,
              ),
              value: hapticsEnabled,
              onChanged: (value) {
                if (value) {
                  notifier.setHapticsEnabled(true);
                  S1Haptics.selection();
                } else {
                  S1Haptics.selection();
                  notifier.setHapticsEnabled(false);
                }
              },
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              shape: const RoundedRectangleBorder(
                borderRadius: S1Shape.small,
              ),
            ),
            SwitchListTile(
              secondary: Icon(
                Icons.format_clear,
                color: scheme.onSurfaceVariant,
              ),
              title: const Text('去除特殊样式'),
              subtitle: Text(
                '全局去掉帖子中的彩色字、底色和高亮字号，便于阅读；也可在楼层菜单对本楼临时去除。',
                style: subtitleStyle,
              ),
              value: stripSpecialStyles,
              onChanged: (value) {
                S1Haptics.selection();
                notifier.setStripSpecialStyles(value);
              },
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              shape: const RoundedRectangleBorder(
                borderRadius: S1Shape.small,
              ),
            ),
            SwitchListTile(
              secondary: Icon(
                Icons.vertical_align_top,
                color: scheme.onSurfaceVariant,
              ),
              title: const Text('隐藏置顶帖'),
              subtitle: Text(
                '默认隐藏各版块置顶帖，可在版块更多菜单中单独覆盖。',
                style: subtitleStyle,
              ),
              value: hideStickyThreads,
              onChanged: (value) {
                S1Haptics.selection();
                notifier.setHideStickyThreads(value);
              },
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              shape: const RoundedRectangleBorder(
                borderRadius: S1Shape.small,
              ),
            ),
            // 自成语义节点：不隔离时本分区标题与密度说明会并进这个可点行，
            // 整个分区在读屏里变成一个长按钮。
            Semantics(
              container: true,
              child: ListTile(
                leading: Icon(
                  Icons.visibility_off_outlined,
                  color: scheme.onSurfaceVariant,
                ),
                title: const Text('已屏蔽版块'),
                subtitle: Text(
                  hiddenCount == 0 ? '从首页隐藏不感兴趣的版块' : '已屏蔽 $hiddenCount 个版块',
                  style: subtitleStyle,
                ),
                trailing: Icon(
                  Icons.chevron_right,
                  color: scheme.onSurfaceVariant,
                ),
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                shape: const RoundedRectangleBorder(
                  borderRadius: S1Shape.small,
                ),
                onTap: () => context.push('/hidden-forums'),
              ),
            ),
            Semantics(
              container: true,
              child: ListTile(
                leading: Icon(
                  Icons.verified_user_outlined,
                  color: scheme.onSurfaceVariant,
                ),
                title: const Text('安全验证'),
                subtitle: Text(
                  '手动完成 Stage1st 人机安全验证（页面无法加载时使用）',
                  style: subtitleStyle,
                ),
                trailing: Icon(
                  Icons.chevron_right,
                  color: scheme.onSurfaceVariant,
                ),
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                shape: const RoundedRectangleBorder(
                  borderRadius: S1Shape.small,
                ),
                onTap: () async {
                  S1Haptics.selection();
                  final verified = await ref
                      .read(esaVerificationCoordinatorProvider)
                      .requestVerification(
                        targetUri: Uri.parse(
                          EsaChallengeDetector.verificationUrl,
                        ),
                        userInitiated: true,
                      );
                  if (verified && context.mounted) {
                    S1SnackBar.show(context, message: '安全验证已通过');
                  }
                },
              ),
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SwitchListTile(
                    secondary: Icon(
                      Icons.view_agenda_outlined,
                      color: scheme.onSurfaceVariant,
                    ),
                    title: const Text('窄屏列表铺满'),
                    subtitle: Text(
                      '窗口宽度不足 600 时去掉主题列表和楼层卡片的左右边距与圆角（一般是竖屏手机）。',
                      style: subtitleStyle,
                    ),
                    value: compactListFullBleed,
                    onChanged: (value) {
                      S1Haptics.selection();
                      notifier.setCompactListFullBleed(value);
                    },
                    contentPadding: EdgeInsets.zero,
                    shape: const RoundedRectangleBorder(
                      borderRadius: S1Shape.small,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text('主题列表密度', style: textTheme.titleSmall),
                  const SizedBox(height: 4),
                  Text(
                    '仅影响版块主题列表。紧凑模式下同一屏可显示更多帖子。',
                    style: subtitleStyle,
                  ),
                  const SizedBox(height: 12),
                  SegmentedButton<ListDensity>(
                    segments: const [
                      ButtonSegment(
                        value: ListDensity.standard,
                        label: Text('标准'),
                      ),
                      ButtonSegment(
                        value: ListDensity.compact,
                        label: Text('紧凑'),
                      ),
                    ],
                    selected: {threadListDensity},
                    showSelectedIcon: false,
                    onSelectionChanged: (selection) {
                      S1Haptics.selection();
                      notifier.setThreadListDensity(selection.first);
                    },
                  ),
                  const SizedBox(height: 16),
                  Text('楼层密度', style: textTheme.titleSmall),
                  const SizedBox(height: 4),
                  Text(
                    '仅影响帖子详情楼层卡片外壳，正文排版不变。',
                    style: subtitleStyle,
                  ),
                  const SizedBox(height: 12),
                  SegmentedButton<ListDensity>(
                    segments: const [
                      ButtonSegment(
                        value: ListDensity.standard,
                        label: Text('标准'),
                      ),
                      ButtonSegment(
                        value: ListDensity.compact,
                        label: Text('紧凑'),
                      ),
                    ],
                    selected: {postListDensity},
                    showSelectedIcon: false,
                    onSelectionChanged: (selection) {
                      S1Haptics.selection();
                      notifier.setPostListDensity(selection.first);
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
