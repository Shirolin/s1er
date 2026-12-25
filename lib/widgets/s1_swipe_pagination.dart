import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/s1_haptics.dart';
import '../utils/boundary_feedback.dart';
import '../utils/scroll_motion.dart';
import 's1_fab_layout.dart';
import 's1_scroll_boundary_listener.dart';
import 's1_terminal_left_swipe.dart';
import 'skeleton/s1_swipe_adjacent_skeleton.dart';

export 'skeleton/s1_swipe_adjacent_skeleton.dart'
    show S1SwipeAdjacentSkeletonStyle;

typedef S1PageBuilder = Widget Function(
  BuildContext context,
  ScrollController scrollController,
);

typedef S1PageChangeCallback = Future<void> Function(int page);

typedef S1PageBoundaryCallback = void Function(BoundaryEdge edge);

/// 三槽 [PageView] 左右滑动翻页，与底部分页栏双向同步。
///
/// 始终将当前页放在中间槽（index 1），滑动到两侧槽后触发 [onPageChanged]，
/// 数据返回后重置回中心槽。
class S1SwipePagination extends StatefulWidget {
  const S1SwipePagination({
    super.key,
    required this.currentPage,
    required this.totalPages,
    required this.onPageChanged,
    required this.pageBuilder,
    this.onScrollMetricsChanged,
    this.onBoundaryHit,
    this.boundaryFeedback,
    this.onTerminalRefresh,
    this.enabled = true,
    this.showPagingIndicator = true,
    this.adjacentSkeletonStyle = S1SwipeAdjacentSkeletonStyle.generic,
  });

  /// 当前页码（1-based）。
  final int currentPage;

  /// 总页数。
  final int totalPages;

  /// 翻页回调（滑动或外部分页栏触发后由父级调用 API）。
  final S1PageChangeCallback onPageChanged;

  /// 构建当前页可滚动内容。
  final S1PageBuilder pageBuilder;

  /// 当前页滚动状态，供 FAB「返回顶部」等使用。
  final ValueChanged<S1ScrollMetrics>? onScrollMetricsChanged;

  /// 首/末页横滑越界（便于测试）；默认走 [boundaryFeedback]。
  final S1PageBoundaryCallback? onBoundaryHit;

  /// 越界节流控制器；为 null 时使用内部默认实例。
  final BoundaryFeedbackController? boundaryFeedback;

  /// 末页左滑一次、或纵滑触底继续上划：刷新当前页（由父级实现）。
  ///
  /// 单页不启用 [PageView]；触底后的左滑由 [S1TerminalLeftSwipe] 处理。
  final Future<void> Function()? onTerminalRefresh;

  /// 是否启用左右滑动翻页。单页自动禁用 [PageView]。
  final bool enabled;

  /// 滑动翻页时是否在内容区顶部显示进度条。
  ///
  /// 父级已用 [state.isLoading] 等统一指示加载时（如版块列表筛选栏上方）应关闭，
  /// 避免与父级进度条叠成两条。
  final bool showPagingIndicator;

  /// 左右侧槽横滑预览用的列表骨架样式（不含真实邻页数据）。
  final S1SwipeAdjacentSkeletonStyle adjacentSkeletonStyle;

  /// 外层横向 [PageView] 相对内层纵向列表的 touchSlop 放大倍数。
  ///
  /// 仅作用于外层 [PageView]，子槽内还原原始 [MediaQuery]，使竖向列表在斜向
  /// 下滑时优先赢得手势竞技场，同时保持较短的水平起手死区避免手感发粘。
  @visibleForTesting
  static const double horizontalTouchSlopFactor = 1.5;

  /// 外层横向 [PageView] 的最小 touchSlop（逻辑像素），兜底 Android 低 slop 机型（如 8dp）。
  @visibleForTesting
  static const double minHorizontalTouchSlop = 18.0;

  /// 外层横向 [PageView] 的最大 touchSlop（逻辑像素），防止高 slop 平台起手死区过大。
  @visibleForTesting
  static const double maxHorizontalTouchSlop = 27.0;

  /// 计算外层 [PageView] 应使用的横向 touchSlop。
  @visibleForTesting
  static double resolveHorizontalTouchSlop(double? baseTouchSlop) {
    final effectiveBase = baseTouchSlop ?? kTouchSlop;
    return (effectiveBase * horizontalTouchSlopFactor).clamp(
      minHorizontalTouchSlop,
      maxHorizontalTouchSlop,
    );
  }

  @override
  State<S1SwipePagination> createState() => S1SwipePaginationState();
}

class S1SwipePaginationState extends State<S1SwipePagination>
    with SingleTickerProviderStateMixin {
  static const int _centerSlot = 1;
  static const Duration _arrivalFadeDuration = Duration(milliseconds: 120);
  static const double _slotSettleTolerance = 0.02;

  late PageController _pageController;
  late ScrollController _scrollController;
  late BoundaryFeedbackController _boundaryFeedback;
  late final AnimationController _arrivalFadeController;
  late final CurvedAnimation _arrivalFadeAnimation;
  bool _lastPageRefreshDispatchedThisGesture = false;
  bool _isPaging = false;
  int? _pendingPage;

  @override
  void initState() {
    super.initState();
    _boundaryFeedback = widget.boundaryFeedback ?? BoundaryFeedbackController();
    _pageController = PageController(initialPage: _centerSlot);
    _scrollController = _createScrollController();
    _arrivalFadeController = AnimationController(
      vsync: this,
      duration: _arrivalFadeDuration,
      value: 1.0,
    );
    _arrivalFadeAnimation = CurvedAnimation(
      parent: _arrivalFadeController,
      curve: Curves.easeOutCubic,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scheduleScrollMetricsNotification();
    });
  }

  @override
  void didUpdateWidget(covariant S1SwipePagination oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.boundaryFeedback != null &&
        widget.boundaryFeedback != oldWidget.boundaryFeedback) {
      _boundaryFeedback = widget.boundaryFeedback!;
    }
    if (oldWidget.currentPage != widget.currentPage &&
        widget.currentPage != _pendingPage) {
      _boundaryFeedback.reset();
      _lastPageRefreshDispatchedThisGesture = false;
      _resetScrollForPageChange();
    }
  }

  @override
  void dispose() {
    _arrivalFadeAnimation.dispose();
    _arrivalFadeController.dispose();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _pageController.dispose();
    super.dispose();
  }

  ScrollController _createScrollController() {
    final controller = ScrollController();
    controller.addListener(_onScroll);
    return controller;
  }

  void _replaceScrollController() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _scrollController = _createScrollController();
  }

  /// 翻页后回到新页顶部（底栏翻页不经 [_requestPage]，也须重置）。
  void _resetScrollForPageChange() {
    _replaceScrollController();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_scrollController.hasClients) {
        for (final position in _scrollController.positions) {
          if (position.hasContentDimensions) {
            position.jumpTo(0);
          }
        }
      }
      _realignPageViewToCenter();
      _scheduleScrollMetricsNotification();
    });
  }

  /// 外部分页栏 / 跳转最新等不经 [_requestPage] 的换页后，复位中心槽。
  /// 滑动翻页由 [_requestPage] 自行收尾，此处直接跳过，避免重复复位。
  void syncAfterExternalPageChange() {
    if (_isPaging) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _realignPageViewToCenter();
      _scheduleScrollMetricsNotification();
    });
  }

  void _realignPageViewToCenter() {
    if (_pageController.hasClients &&
        _pageController.page?.round() != _centerSlot) {
      _pageController.jumpToPage(_centerSlot);
    }
  }

  void _scheduleScrollMetricsNotification() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_notifyScrollMetrics()) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _notifyScrollMetrics();
      });
    });
  }

  /// 返回 `true` 表示已上报有效 metrics。
  bool _notifyScrollMetrics() {
    if (!_scrollController.hasClients ||
        !_scrollController.position.hasContentDimensions) {
      return false;
    }
    final position = _scrollController.position;
    widget.onScrollMetricsChanged?.call(
      S1ScrollMetrics(
        offset: position.pixels,
        viewportDimension: position.viewportDimension,
        maxScrollExtent: position.maxScrollExtent,
      ),
    );
    return true;
  }

  void _onScroll() => _notifyScrollMetrics();

  /// 将当前页滚动回顶部（供 FAB 等外部调用）。
  Future<void> scrollToTop() async {
    if (!_scrollController.hasClients) return;
    for (final position in _scrollController.positions) {
      if (position.hasContentDimensions) {
        await S1ScrollMotion.animateTo(position, position.minScrollExtent);
      }
    }
  }

  /// 刷新完成后复位触底节流，便于下一次手势重新走触觉 → 刷新。
  void resetBoundaryFeedback() {
    _boundaryFeedback.reset();
    _lastPageRefreshDispatchedThisGesture = false;
  }

  /// 将当前页滚动到底部。
  ///
  /// [ListView.builder] 等在滚动中会逐步构建子项，[maxScrollExtent] 可能在
  /// 动画过程中增长；单次 [animateTo] 会停在过期的 extent，故循环校正。
  Future<void> scrollToBottom() async {
    if (!_scrollController.hasClients) return;
    for (final position in _scrollController.positions) {
      if (position.hasContentDimensions) {
        await S1ScrollMotion.animateToMaxExtent(position);
      }
    }
  }

  bool get _canSwipeToPrevious => widget.currentPage > 1;

  bool get _canSwipeToNext => widget.currentPage < widget.totalPages;

  bool get _usePageView => widget.enabled && widget.totalPages > 1;

  ScrollPhysics get _pagePhysics => BoundedSwipePaginationPhysics(
        getCurrentPage: () => widget.currentPage,
        getTotalPages: () => widget.totalPages,
      );

  void _onHorizontalBoundaryBlocked(BoundaryEdge edge) {
    widget.onBoundaryHit?.call(edge);
    if (!mounted) return;
    if (edge == BoundaryEdge.lastPage && widget.onTerminalRefresh != null) {
      final result = _boundaryFeedback.hit(
        context,
        edge,
        showMessage: false,
        haptic: false,
      );
      if (result != BoundaryHitResult.ignored &&
          !_lastPageRefreshDispatchedThisGesture) {
        _lastPageRefreshDispatchedThisGesture = true;
        unawaited(widget.onTerminalRefresh!());
      }
      return;
    }
    _boundaryFeedback.hit(context, edge);
  }

  bool _onPageViewScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollEndNotification) {
      _lastPageRefreshDispatchedThisGesture = false;
      _handlePageViewScrollEnd();
      return false;
    }
    if (notification is! OverscrollNotification) return false;
    if (!_pageController.hasClients) return false;

    final page = _pageController.page;
    if (page == null) return false;
    // 中心槽附近才认首末越界，避免翻页动画中误触。
    if ((page - _centerSlot).abs() > 0.05) return false;

    if (notification.overscroll < 0 && !_canSwipeToPrevious) {
      _onHorizontalBoundaryBlocked(BoundaryEdge.firstPage);
    } else if (notification.overscroll > 0 && !_canSwipeToNext) {
      _onHorizontalBoundaryBlocked(BoundaryEdge.lastPage);
    }
    return false;
  }

  void _handlePageViewScrollEnd() {
    if (!_pageController.hasClients || _isPaging) return;

    final page = _pageController.page;
    if (page == null) return;

    final settledSlot = page.round();
    if ((page - settledSlot).abs() > _slotSettleTolerance) {
      _snapToNearestSlot();
      return;
    }

    if (settledSlot != _centerSlot) {
      _onSlotSettled(settledSlot);
    }
  }

  Future<void> _requestPage(int page) async {
    if (_isPaging || page == widget.currentPage) {
      if (_pageController.hasClients) {
        _pageController.jumpToPage(_centerSlot);
      }
      return;
    }

    setState(() {
      _isPaging = true;
      _pendingPage = page;
    });
    S1Haptics.selection();

    var succeeded = false;
    try {
      await widget.onPageChanged(page);
      succeeded = true;
    } finally {
      if (mounted) {
        _realignPageViewToCenter();
        _resetScrollForPageChange();
        setState(() {
          _isPaging = false;
          _pendingPage = null;
        });
        final disableAnimations =
            MediaQuery.maybeDisableAnimationsOf(context) ?? false;
        if (succeeded && !disableAnimations) {
          _arrivalFadeController.forward(from: 0.0);
        } else {
          _arrivalFadeController.value = 1.0;
        }
      }
    }
  }

  void _onSlotSettled(int index) {
    if (index == _centerSlot || _isPaging) return;

    final targetPage =
        index < _centerSlot ? widget.currentPage - 1 : widget.currentPage + 1;

    if (targetPage < 1 || targetPage > widget.totalPages) {
      if (_pageController.hasClients) {
        _pageController.jumpToPage(_centerSlot);
      }
      return;
    }

    _requestPage(targetPage);
  }

  void _snapToNearestSlot() {
    if (!_pageController.hasClients || _isPaging) return;

    final page = _pageController.page;
    if (page == null) return;

    final nearest = page.round();
    if (nearest != page) {
      _pageController.animateToPage(
        nearest,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
      );
    }
  }

  Widget _buildSlotContent(BuildContext context, int slot) {
    if (slot == _centerSlot) {
      return FadeTransition(
        opacity: _arrivalFadeAnimation,
        child: KeyedSubtree(
          key: ValueKey(widget.currentPage),
          child: S1ScrollBoundaryListener(
            isTerminal: widget.currentPage >= widget.totalPages,
            feedback: _boundaryFeedback,
            onRefresh: widget.onTerminalRefresh,
            child: widget.pageBuilder(context, _scrollController),
          ),
        ),
      );
    }

    final canShowSkeleton =
        slot < _centerSlot ? _canSwipeToPrevious : _canSwipeToNext;

    if (!canShowSkeleton) {
      return ColoredBox(
        key: ValueKey('s1-swipe-slot-placeholder-$slot'),
        color: S1Surface.page(Theme.of(context).colorScheme),
        child: const SizedBox.expand(),
      );
    }

    return KeyedSubtree(
      key: ValueKey('s1-swipe-slot-skeleton-$slot'),
      child: S1SwipeAdjacentSkeleton(style: widget.adjacentSkeletonStyle),
    );
  }

  Widget _buildPagedBody(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final originalMediaQuery = MediaQuery.of(context);
    final horizontalTouchSlop = S1SwipePagination.resolveHorizontalTouchSlop(
      originalMediaQuery.gestureSettings.touchSlop,
    );
    final horizontalMediaQuery = originalMediaQuery.copyWith(
      gestureSettings: DeviceGestureSettings(touchSlop: horizontalTouchSlop),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_isPaging && widget.showPagingIndicator)
          LinearProgressIndicator(
            minHeight: 2,
            backgroundColor: scheme.surfaceContainer,
            color: scheme.primary,
          ),
        Expanded(
          child: Semantics(
            label: '左右滑动可翻页',
            child: NotificationListener<ScrollNotification>(
              onNotification: _onPageViewScrollNotification,
              child: MediaQuery(
                data: horizontalMediaQuery,
                child: IgnorePointer(
                  ignoring: _isPaging,
                  child: PageView(
                    controller: _pageController,
                    // 使用自定义 PageScrollPhysics 处理动量投影吸附，并在
                    // ScrollEndNotification 落稳后再提交翻页，确保拖拽全程可撤回。
                    pageSnapping: false,
                    physics: _pagePhysics,
                    children: List.generate(
                      3,
                      (index) => MediaQuery(
                        data: originalMediaQuery,
                        child: _buildSlotContent(context, index),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSinglePageBody(BuildContext context) {
    // 始终套 [S1TerminalLeftSwipe]：按 onRefresh 增删会让子树重建，
    // 列表滚动位置随之归零（如进入多选分享模式时）。
    return S1TerminalLeftSwipe(
      scrollController: _scrollController,
      feedback: _boundaryFeedback,
      onRefresh: widget.onTerminalRefresh,
      child: S1ScrollBoundaryListener(
        isTerminal: true,
        feedback: _boundaryFeedback,
        onRefresh: widget.onTerminalRefresh,
        child: widget.pageBuilder(context, _scrollController),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_usePageView) {
      return _buildSinglePageBody(context);
    }
    return _buildPagedBody(context);
  }
}

typedef PageIndexGetter = int Function();

/// 限制首尾页越界滑动，并修正中心页双向甩动吸附不对称的问题。
///
/// [getCurrentPage] / [getTotalPages] 在每次手势计算时读取，避免 ScrollPosition
/// 复用旧 physics 实例时仍按创建时的页码锁死横滑。
@visibleForTesting
class BoundedSwipePaginationPhysics extends PageScrollPhysics {
  // 含运行时页码回调，无法 const。
  // ignore: prefer_const_constructors_in_immutables
  BoundedSwipePaginationPhysics({
    required this.getCurrentPage,
    required this.getTotalPages,
    super.parent,
  });

  final PageIndexGetter getCurrentPage;
  final PageIndexGetter getTotalPages;

  /// 动量投影时间常数（秒）：决定松手速度折算为虚拟页面位移的权重。
  @visibleForTesting
  static const double projectionTimeSeconds = 0.24;

  /// 速度折算参考视口上限（逻辑像素）：使宽屏设备与手机保持一致的物理快甩手感。
  @visibleForTesting
  static const double maxVelocityReferenceViewport = 420.0;

  /// 允许借由快甩跨槽翻页的最小实际离中位移（逻辑像素），防止极轻微横蹭误翻。
  @visibleForTesting
  static const double minFlingDisplacement = 24.0;

  bool get _canSwipeToPrevious => getCurrentPage() > 1;

  bool get _canSwipeToNext => getCurrentPage() < getTotalPages();

  @override
  BoundedSwipePaginationPhysics applyTo(ScrollPhysics? ancestor) {
    return BoundedSwipePaginationPhysics(
      getCurrentPage: getCurrentPage,
      getTotalPages: getTotalPages,
      parent: buildParent(ancestor),
    );
  }

  @override
  double applyBoundaryConditions(ScrollMetrics position, double value) {
    if (!position.hasViewportDimension || position.viewportDimension == 0) {
      return super.applyBoundaryConditions(position, value);
    }

    final currentIndex = _pageIndex(position);

    if (!_canSwipeToPrevious && value < position.pixels && currentIndex <= 1) {
      return value - position.pixels;
    }
    if (!_canSwipeToNext && value > position.pixels && currentIndex >= 1) {
      return value - position.pixels;
    }

    return super.applyBoundaryConditions(position, value);
  }

  double _pageIndex(ScrollMetrics position) {
    if (position is PageMetrics && position.page != null) {
      return position.page!;
    }
    return position.pixels / position.viewportDimension;
  }

  double _pagePixels(ScrollMetrics position, double page) {
    return page * position.viewportDimension;
  }

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    if ((velocity <= 0.0 && position.pixels <= position.minScrollExtent) ||
        (velocity >= 0.0 && position.pixels >= position.maxScrollExtent)) {
      return super.createBallisticSimulation(position, velocity);
    }

    if (!position.hasViewportDimension || position.viewportDimension <= 0) {
      return super.createBallisticSimulation(position, velocity);
    }

    final tolerance = toleranceFor(position);
    final viewport = position.viewportDimension;
    final page = _pageIndex(position);
    final offsetPages = page - 1.0;
    final displacement = offsetPages * viewport;
    final effectiveViewport = math.min(viewport, maxVelocityReferenceViewport);
    final projectedDelta =
        offsetPages + (velocity / effectiveViewport) * projectionTimeSeconds;

    double targetPage = 1.0;
    if (projectedDelta >= 0.5 &&
        _canSwipeToNext &&
        (offsetPages >= 0.5 || displacement >= minFlingDisplacement)) {
      targetPage = 2.0;
    } else if (projectedDelta <= -0.5 &&
        _canSwipeToPrevious &&
        (offsetPages <= -0.5 || displacement <= -minFlingDisplacement)) {
      targetPage = 0.0;
    }

    final target = _pagePixels(position, targetPage);
    if (target != position.pixels) {
      return ScrollSpringSimulation(
        spring,
        position.pixels,
        target,
        velocity,
        tolerance: tolerance,
      );
    }
    return null;
  }
}
