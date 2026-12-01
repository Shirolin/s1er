import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/app_prompt_coordinator.dart';
import '../providers/update_check_provider.dart';
import 'app_update_dialog.dart';

/// 消费 [updateCheckProvider] 的 pendingPrompt，经 [AppPromptCoordinator] 排队后弹窗。
class UpdatePromptHost extends ConsumerStatefulWidget {
  const UpdatePromptHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<UpdatePromptHost> createState() => _UpdatePromptHostState();
}

class _UpdatePromptHostState extends ConsumerState<UpdatePromptHost> {
  var _showing = false;

  @override
  Widget build(BuildContext context) {
    ref.listen<UpdateCheckState>(updateCheckProvider, (previous, next) {
      final prompt = next.pendingPrompt;
      if (prompt == null || _showing) return;
      _showing = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) {
          _showing = false;
          return;
        }
        final notifier = ref.read(updateCheckProvider.notifier);
        final coordinator = ref.read(appPromptCoordinatorProvider);
        try {
          await coordinator.runExclusive(
            priority: AppPromptPriority.appUpdate,
            action: () async {
              if (!mounted) return;
              final latestPrompt = ref.read(updateCheckProvider).pendingPrompt;
              if (latestPrompt == null) return;
              await showAppUpdateDialog(
                context,
                evaluation: latestPrompt,
                onPromptInteracted: notifier.markPromptInteracted,
                onIgnoreVersion: notifier.ignoreVersion,
              );
            },
          );
        } finally {
          if (mounted) {
            notifier.clearPendingPrompt();
          }
          _showing = false;
        }
      });
    });

    return widget.child;
  }
}
