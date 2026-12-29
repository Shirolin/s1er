import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

/// 当楼层声明了附件数量（`postlist[].attachment > 0`），但服务端未返回附件元数据
/// （如游客态 `attachments == null`）时显示的占位提示条。
class PostAttachmentNotice extends StatelessWidget {
  const PostAttachmentNotice({
    super.key,
    required this.attachmentCount,
  });

  final int attachmentCount;

  @override
  Widget build(BuildContext context) {
    if (attachmentCount <= 0) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: S1Alpha.half),
        borderRadius: S1Shape.small,
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Row(
        children: [
          Icon(
            Icons.attach_file,
            size: 16,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '本帖包含 $attachmentCount 个附件',
              style: textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
