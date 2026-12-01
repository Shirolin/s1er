import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app.dart' show rootNavigatorKey;
import '../providers/talker_provider.dart';
import '../providers/update_check_provider.dart';
import '../providers/update_download_provider.dart';
import '../theme/app_theme.dart';
import '../utils/post_link_resolver.dart';
import '../utils/s1_snack_bar.dart';

typedef ExternalUrlLauncher = Future<bool> Function(
  Uri uri, {
  LaunchMode mode,
});

/// M3 升级提醒：Android / Windows 可应用内更新，同时在初始态即提供浏览器下载与网盘备选。
Future<void> showAppUpdateDialog(
  BuildContext context, {
  required UpdateEvaluation evaluation,
  required void Function({String? targetVersion}) onPromptInteracted,
  required void Function(String version) onIgnoreVersion,
  ExternalUrlLauncher? launchUrlFn,
  ProviderContainer? container,
}) async {
  final launch = launchUrlFn ??
      ((Uri uri, {LaunchMode mode = LaunchMode.platformDefault}) =>
          launchUrl(uri, mode: mode));

  final targetContext = rootNavigatorKey.currentContext ?? context;

  // Capture container before the dialog so reset still works after pop.
  ProviderContainer? captured;
  try {
    captured = container ?? ProviderScope.containerOf(targetContext);
  } on Object {
    captured = container;
  }

  await showDialog<void>(
    context: targetContext,
    barrierDismissible: true,
    builder: (ctx) {
      final dialog = _AppUpdateDialogBody(
        evaluation: evaluation,
        onIgnoreVersion: onIgnoreVersion,
        onPromptInteracted: () => onPromptInteracted(
          targetVersion: evaluation.manifest.latest,
        ),
        launchUrlFn: launch,
      );
      if (container != null) {
        return UncontrolledProviderScope(
          container: container,
          child: dialog,
        );
      }
      return dialog;
    },
  );

  try {
    captured?.read(updateDownloadProvider.notifier).reset();
  } on Object {
    // container 可能已 dispose
  }
}

class _AppUpdateDialogBody extends ConsumerStatefulWidget {
  const _AppUpdateDialogBody({
    required this.evaluation,
    required this.onIgnoreVersion,
    required this.onPromptInteracted,
    required this.launchUrlFn,
  });

  final UpdateEvaluation evaluation;
  final void Function(String version) onIgnoreVersion;
  final VoidCallback onPromptInteracted;
  final ExternalUrlLauncher launchUrlFn;

  @override
  ConsumerState<_AppUpdateDialogBody> createState() =>
      _AppUpdateDialogBodyState();
}

class _AppUpdateDialogBodyState extends ConsumerState<_AppUpdateDialogBody> {
  UpdateEvaluation get evaluation => widget.evaluation;

  bool get _useInApp => !kIsWeb && evaluation.canInAppDownload;

  bool get _useAndroidSystemDownload =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      evaluation.canInAppDownload;

  String get _externalDownloadLabel =>
      _useAndroidSystemDownload ? '系统下载' : '浏览器打开';

  Future<void> _openExternal(String url, {String? snackAfter}) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !PostLinkResolver.isAllowedExternalUri(uri)) {
      if (mounted) {
        S1SnackBar.show(context, message: '无法打开链接');
      }
      return;
    }
    try {
      final ok = await widget.launchUrlFn(
        uri,
        mode: LaunchMode.externalApplication,
      );
      if (!ok && mounted) {
        S1SnackBar.show(context, message: '无法打开链接');
        return;
      }
      if (snackAfter != null && mounted) {
        S1SnackBar.show(context, message: snackAfter);
      }
    } on Object {
      if (mounted) {
        S1SnackBar.show(context, message: '无法打开链接');
      }
    }
  }

  Future<void> _openNetdisk({bool closeAfter = false}) async {
    final hint = evaluation.netdiskHint;
    await _openExternal(
      evaluation.netdiskUrl,
      snackAfter: hint == null ? '已打开网盘' : '已打开网盘；若需要提取码请查看上方说明',
    );
    if (closeAfter && mounted) {
      Navigator.of(context).pop();
    }
  }

  /// 直接使用系统浏览器打开发布页或下载链接（不走应用内下载或 Android DownloadManager）。
  Future<void> _openInBrowserDirectly({bool closeAfter = false}) async {
    final fallback = evaluation.resolveBrowserFallbackUrl();
    if (fallback.isEmpty) {
      if (mounted) {
        S1SnackBar.show(context, message: '无法打开链接');
      }
      return;
    }
    await _openExternal(
      fallback,
      snackAfter: fallback != evaluation.downloadUrl
          ? '已打开发布页。手机浏览器打开 GitHub 安装包常会卡在 100%，请改用网盘'
          : null,
    );
    if (closeAfter && mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _openBrowserDownload({bool closeAfter = false}) async {
    final url = evaluation.downloadUrl;
    if (url.isEmpty) {
      if (mounted) {
        S1SnackBar.show(context, message: '无法打开链接');
      }
      return;
    }

    if (_useAndroidSystemDownload && evaluation.isDownloadUrlAllowed) {
      try {
        await ref.read(appUpdateInstallerProvider).enqueueSystemDownload(
              url: url,
              fileName: evaluation.apkFileNameForDownload,
            );
        if (mounted) {
          S1SnackBar.show(
            context,
            message: '已交给系统下载，完成后会调起安装；也可在通知栏点开',
          );
          if (closeAfter) {
            Navigator.of(context).pop();
          }
        }
        return;
      } on Object catch (e, st) {
        ref
            .read(talkerProvider)
            .warning('System APK download enqueue failed: $e $st');
      }
    }

    await _openInBrowserDirectly(closeAfter: closeAfter);
  }

  Future<void> _startInApp() async {
    final notifier = ref.read(updateDownloadProvider.notifier);
    try {
      await notifier.startInAppUpdate(evaluation);
      final phase = ref.read(updateDownloadProvider).phase;
      if (phase == UpdateDownloadPhase.idle && mounted) {
        // 安装器已调起
        Navigator.of(context).pop();
      }
    } on Object catch (e) {
      if (mounted) {
        S1SnackBar.show(context, message: '更新失败：$e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final download = ref.watch(updateDownloadProvider);
    final force = evaluation.availability == UpdateAvailability.force;
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final failed = download.phase == UpdateDownloadPhase.failed;
    final needsPermission =
        download.phase == UpdateDownloadPhase.needsPermission;
    final downloading = download.phase == UpdateDownloadPhase.downloading ||
        download.phase == UpdateDownloadPhase.installing;

    final title = failed
        ? '下载失败'
        : needsPermission
            ? '需要安装权限'
            : (force ? '需要更新' : '发现新版本');

    final titleIcon = failed
        ? Icons.error_outline
        : needsPermission
            ? Icons.security_outlined
            : Icons.system_update_outlined;
    final titleIconColor = failed ? scheme.error : scheme.primary;

    return AlertDialog(
      title: Row(
        children: [
          Icon(titleIcon, color: titleIconColor),
          const SizedBox(width: 10),
          Expanded(
            child: Text(title, style: textTheme.headlineSmall),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: SingleChildScrollView(
          child: _buildContent(
            scheme: scheme,
            textTheme: textTheme,
            download: download,
            force: force,
            failed: failed,
            needsPermission: needsPermission,
            downloading: downloading,
          ),
        ),
      ),
      actionsOverflowDirection: VerticalDirection.down,
      actions: _buildActions(
        download: download,
        force: force,
        failed: failed,
        needsPermission: needsPermission,
        downloading: downloading,
      ),
    );
  }

  Widget _buildContent({
    required ColorScheme scheme,
    required TextTheme textTheme,
    required UpdateDownloadState download,
    required bool force,
    required bool failed,
    required bool needsPermission,
    required bool downloading,
  }) {
    final notes = evaluation.manifest.notes.trim();
    final hint = evaluation.netdiskHint;

    if (downloading) {
      final isInstalling = download.phase == UpdateDownloadPhase.installing;
      final percent =
          (download.progress * 100).clamp(0, 100).toStringAsFixed(0);
      final label =
          isInstalling ? (download.message ?? '正在调起安装…') : '正在下载… $percent%';
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildInfoPanel(
            scheme: scheme,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(label, style: textTheme.bodyMedium),
                const SizedBox(height: 12),
                LinearProgressIndicator(
                  value: isInstalling ? null : download.progress,
                ),
              ],
            ),
          ),
          if (evaluation.hasNetdisk && hint != null) ...[
            const SizedBox(height: 12),
            Text(
              hint,
              style: textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      );
    }

    if (needsPermission) {
      return _buildInfoPanel(
        scheme: scheme,
        child: Text(
          download.message ?? '请允许「安装未知应用」后返回继续更新。',
          style: textTheme.bodyMedium,
        ),
      );
    }

    if (failed) {
      return _buildFailedContent(
        scheme: scheme,
        textTheme: textTheme,
        download: download,
        hint: hint,
      );
    }

    return _buildNormalContent(
      scheme: scheme,
      textTheme: textTheme,
      force: force,
      notes: notes,
      hint: hint,
    );
  }

  Widget _buildNormalContent({
    required ColorScheme scheme,
    required TextTheme textTheme,
    required bool force,
    required String notes,
    required String? hint,
  }) {
    final blocked = evaluation.blockedReason;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildVersionComparisonCard(
          scheme: scheme,
          textTheme: textTheme,
          force: force,
        ),
        if (notes.isNotEmpty) ...[
          const SizedBox(height: 12),
          _buildInfoPanel(
            scheme: scheme,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '更新内容',
                  style: textTheme.labelMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 6),
                Text(notes, style: textTheme.bodyMedium),
              ],
            ),
          ),
        ],
        if (blocked != null && blocked.isNotEmpty) ...[
          const SizedBox(height: 12),
          _buildNoticeBanner(
            scheme: scheme,
            textTheme: textTheme,
            message: '上次自动更新未成功：$blocked',
          ),
        ],
        if (_shouldShowAlternativeChannels) ...[
          const SizedBox(height: 16),
          _buildAlternativeDownloadSection(
            scheme: scheme,
            textTheme: textTheme,
            hint: hint,
          ),
        ],
      ],
    );
  }

  Widget _buildFailedContent({
    required ColorScheme scheme,
    required TextTheme textTheme,
    required UpdateDownloadState download,
    required String? hint,
  }) {
    final detailBuffer = StringBuffer(
      download.message?.trim().isNotEmpty == true
          ? '${download.message}\n直链下载失败，可能是网络受限。'
          : '直链下载失败，可能是网络受限。',
    );
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      detailBuffer.write('\n手机浏览器打开 GitHub 安装包常会卡在 100% 不出安装按钮。');
      if (evaluation.hasNetdisk) {
        detailBuffer.write('可用网盘获取安装包。');
      } else {
        detailBuffer.write('可尝试系统下载或打开发布页。');
      }
    } else if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
      detailBuffer.write('\n可用浏览器打开 ZIP 手动解压覆盖。');
    } else if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
      detailBuffer.write('\niOS 请前往发布页获取新版本，用 Xcode 或爱思助手安装。');
    } else if (evaluation.hasNetdisk) {
      detailBuffer.write('可用网盘获取安装包。');
    } else {
      detailBuffer.write('可尝试打开发布页。');
    }

    final blocked = evaluation.blockedReason;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildNoticeBanner(
          scheme: scheme,
          textTheme: textTheme,
          message: detailBuffer.toString(),
        ),
        if (hint != null) ...[
          const SizedBox(height: 12),
          Text(
            hint,
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        if (blocked != null && blocked.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            '上次自动更新未成功：$blocked',
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildVersionComparisonCard({
    required ColorScheme scheme,
    required TextTheme textTheme,
    required bool force,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: S1Shape.medium,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              Text(
                '当前 ${evaluation.localVersion}',
                style: textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              Icon(
                Icons.arrow_forward,
                size: 16,
                color: scheme.onSurfaceVariant,
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: S1Shape.small,
                ),
                child: Text(
                  'v${evaluation.manifest.latest}',
                  style: textTheme.labelLarge?.copyWith(
                    color: scheme.onPrimaryContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          if (force) ...[
            const SizedBox(height: 8),
            Text(
              '当前版本过旧，请更新到 ${evaluation.manifest.latest} 以继续获得完整支持。',
              style: textTheme.bodySmall?.copyWith(
                color: scheme.error,
              ),
            ),
          ],
        ],
      ),
    );
  }

  bool get _shouldShowAlternativeChannels => _useInApp || evaluation.hasNetdisk;

  Widget _buildAlternativeDownloadSection({
    required ColorScheme scheme,
    required TextTheme textTheme,
    required String? hint,
  }) {
    final buttons = <Widget>[
      if (_useInApp)
        OutlinedButton.icon(
          onPressed: () => _openInBrowserDirectly(closeAfter: true),
          icon: const Icon(Icons.open_in_browser, size: 18),
          label: const Text('浏览器下载'),
        ),
      if (_useAndroidSystemDownload)
        OutlinedButton.icon(
          onPressed: () => _openBrowserDownload(closeAfter: false),
          icon: const Icon(Icons.download_outlined, size: 18),
          label: const Text('系统下载'),
        ),
      if (evaluation.hasNetdisk)
        OutlinedButton.icon(
          onPressed: () => _openNetdisk(closeAfter: true),
          icon: const Icon(Icons.cloud_download_outlined, size: 18),
          label: const Text('网盘下载'),
        ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '其他下载方式',
          style: textTheme.labelMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        if (evaluation.hasNetdisk && hint != null) ...[
          const SizedBox(height: 4),
          Text(
            hint,
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: buttons,
        ),
      ],
    );
  }

  Widget _buildInfoPanel({
    required ColorScheme scheme,
    required Widget child,
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: S1Shape.medium,
      ),
      child: child,
    );
  }

  Widget _buildNoticeBanner({
    required ColorScheme scheme,
    required TextTheme textTheme,
    required String message,
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: S1Shape.medium,
      ),
      child: Text(
        message,
        style: textTheme.bodySmall?.copyWith(
          color: scheme.onErrorContainer,
        ),
      ),
    );
  }

  List<Widget> _buildActions({
    required UpdateDownloadState download,
    required bool force,
    required bool failed,
    required bool needsPermission,
    required bool downloading,
  }) {
    final actions = <Widget>[];

    if (downloading) {
      if (download.phase == UpdateDownloadPhase.downloading) {
        actions.add(
          TextButton(
            onPressed: () {
              ref.read(updateDownloadProvider.notifier).cancelDownload();
            },
            child: const Text('取消'),
          ),
        );
      }
      if (evaluation.hasNetdisk) {
        actions.add(
          TextButton(
            onPressed: () async {
              ref.read(updateDownloadProvider.notifier).cancelDownload();
              await _openNetdisk();
            },
            child: const Text('网盘下载'),
          ),
        );
      }
      return actions;
    }

    if (needsPermission) {
      actions.add(
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      );
      actions.add(
        OutlinedButton(
          onPressed: () async {
            await ref
                .read(updateDownloadProvider.notifier)
                .openInstallPermissionSettings();
          },
          child: const Text('去授权'),
        ),
      );
      actions.add(
        FilledButton(
          onPressed: () =>
              ref.read(updateDownloadProvider.notifier).retry(evaluation),
          child: const Text('继续'),
        ),
      );
      return actions;
    }

    if (failed) {
      actions.add(
        TextButton(
          onPressed: () =>
              ref.read(updateDownloadProvider.notifier).retry(evaluation),
          child: const Text('重试'),
        ),
      );
      if (evaluation.hasNetdisk) {
        actions.add(
          TextButton(
            onPressed: _openBrowserDownload,
            child: Text(_externalDownloadLabel),
          ),
        );
        actions.add(
          FilledButton(
            onPressed: () => _openNetdisk(closeAfter: true),
            child: const Text('网盘下载'),
          ),
        );
      } else {
        actions.add(
          FilledButton(
            onPressed: () => _openBrowserDownload(closeAfter: true),
            child: Text(_externalDownloadLabel),
          ),
        );
      }
      return actions;
    }

    // 初始态：底部仅保留 2~3 个核心决策按钮，避免在窄屏折成 4 行右对齐竖排。
    if (!force) {
      actions.add(
        TextButton(
          onPressed: () {
            widget.onIgnoreVersion(evaluation.manifest.latest);
            Navigator.of(context).pop();
          },
          child: const Text('忽略此版'),
        ),
      );

      actions.add(
        TextButton(
          onPressed: () {
            widget.onPromptInteracted();
            Navigator.of(context).pop();
          },
          child: const Text('稍后提醒'),
        ),
      );
    }

    if (_useInApp) {
      actions.add(
        FilledButton(
          onPressed: _startInApp,
          child: const Text('立即更新'),
        ),
      );
    } else {
      actions.add(
        FilledButton(
          onPressed: () => _openBrowserDownload(closeAfter: true),
          child: const Text('去更新'),
        ),
      );
    }

    return actions;
  }
}
