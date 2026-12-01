import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 全局根级打断式弹窗的优先级（数值越小越先出队）。
enum AppPromptPriority {
  /// 用户主动点击触发的人机验证（如错误页「前往验证」/ 设置页「安全验证」）。
  userInitiatedVerification(0),

  /// 应用升级提醒（优先于新功能说明）。
  appUpdate(1),

  /// 前台请求自动触发的 ESA 人机验证。
  autoVerification(2),

  /// 升级后首次启动的新功能说明。
  whatsNew(3);

  const AppPromptPriority(this.rank);

  final int rank;
}

/// 全局弹窗独占仲裁器。
///
/// 统一协调 `UpdatePromptHost`、`WhatsNewPromptHost` 与 `EsaVerificationCoordinator`
/// 等往根 `Navigator` 弹出的打断式页面/对话框：
/// - 同一时刻仅允许一个全局弹窗持有屏幕，避免升级弹窗与滑块验证互相覆盖或误 pop；
/// - 并发到达的弹窗按 [AppPromptPriority] 排入等待队列（同优先级 FIFO），前一个关闭后
///   自动唤醒下一个。
class AppPromptCoordinator {
  AppPromptPriority? _activePriority;
  final List<_PendingPromptSlot> _waiters = <_PendingPromptSlot>[];
  int _nextOrder = 0;

  bool get isBusy => _activePriority != null;

  AppPromptPriority? get activePriority => _activePriority;

  /// 在获取全局弹窗独占租约后执行 [action]，无论成功或异常均保证释放租约并唤醒下一项。
  Future<T> runExclusive<T>({
    required AppPromptPriority priority,
    required Future<T> Function() action,
  }) async {
    await _acquire(priority);
    try {
      return await action();
    } finally {
      _release();
    }
  }

  Future<void> _acquire(AppPromptPriority priority) {
    if (_activePriority == null) {
      _activePriority = priority;
      return Future<void>.value();
    }

    final slot = _PendingPromptSlot(
      priority: priority,
      order: _nextOrder++,
      completer: Completer<void>(),
    );
    _waiters.add(slot);
    _waiters.sort((a, b) {
      final byPriority = a.priority.rank.compareTo(b.priority.rank);
      if (byPriority != 0) return byPriority;
      return a.order.compareTo(b.order);
    });
    return slot.completer.future;
  }

  void _release() {
    if (_waiters.isEmpty) {
      _activePriority = null;
      return;
    }
    final next = _waiters.removeAt(0);
    _activePriority = next.priority;
    if (!next.completer.isCompleted) {
      next.completer.complete();
    }
  }
}

class _PendingPromptSlot {
  _PendingPromptSlot({
    required this.priority,
    required this.order,
    required this.completer,
  });

  final AppPromptPriority priority;
  final int order;
  final Completer<void> completer;
}

final appPromptCoordinatorProvider = Provider<AppPromptCoordinator>((ref) {
  return AppPromptCoordinator();
});
