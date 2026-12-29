import '../widgets/s1_ink_well.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../config/api_config.dart';
import '../config/constants.dart';
import '../models/blacklist_record.dart';
import '../models/list_density.dart';
import '../models/post.dart';
import '../models/reply_submit_result.dart';
import '../models/edit_post_route_extra.dart';
import '../models/edit_post_submit_result.dart';
import '../providers/blacklist_provider.dart';
import '../providers/in_thread_jump_provider.dart';
import '../providers/post_provider.dart';
import '../providers/auth_provider.dart';
import '../providers/reading_history_provider.dart';
import '../providers/settings_provider.dart';
import '../providers/thread_open_intent_provider.dart';
import '../providers/thread_rate_logs_provider.dart';
import '../utils/compose_img_tags.dart';
import '../utils/quote_snapshot_store.dart';
import '../widgets/app_bar_more_menu.dart';
import '../providers/pinned_threads_provider.dart';
import '../widgets/favorite_bookmark_button.dart';
import '../widgets/in_thread_jump_capture.dart';
import '../models/favorite_item.dart';
import '../widgets/pagination_bar.dart';
import '../widgets/post_item.dart';
import '../widgets/poll_card.dart';
import '../widgets/rate_dialog.dart';
import '../widgets/report_dialog.dart';
import '../widgets/s1_confirm_dialog.dart';
import '../widgets/s1_error_view.dart';
import '../widgets/s1_fab_layout.dart';
import '../widgets/s1_swipe_pagination.dart';
import '../widgets/s1_list_boundary_footer.dart';
import '../widgets/scroll_pointer_gate.dart';
import '../widgets/s1_desktop_scaffold.dart';
import '../widgets/s1_content_width.dart';
import '../widgets/s1_reading_column.dart';
import '../widgets/thread_detail_chrome_bridge.dart';
import '../widgets/forum_split_breadcrumb_title.dart';
import '../models/open_scroll_target.dart';
import '../models/thread_destination.dart';
import '../models/thread_open_intent.dart';
import '../utils/page_search.dart';
import '../utils/reading_progress_tracker.dart';
import '../utils/post_plain_text.dart';
import '../utils/scroll_floor.dart';
import '../widgets/s1_click_region.dart';
import '../widgets/s1_local_search_bar.dart';
import '../widgets/thread_locate_skeleton.dart';
import '../widgets/skeleton/s1_async_list_loading.dart';
import '../widgets/skeleton/post_item_skeleton.dart';
import '../utils/s1_snack_bar.dart';
import '../utils/thread_navigation.dart';
import '../providers/post_share_provider.dart';
import '../models/share_floor_data.dart';
import '../utils/share_floor_selection.dart';
import '../theme/app_theme.dart';
import '../theme/s1_haptics.dart';
import '../theme/s1_reading_card_style.dart';

bool shouldRecordReadingProgress(AppSettings settings, AuthState auth) {
  if (!settings.recordReadingHistory) {
    return false;
  }
  if (auth.isLoggedIn && (auth.user?.uid.isEmpty ?? true)) {
    return false;
  }
  return true;
}

/// 末页触底刷新后的去向：页数增加则跳新末页，同页有新楼则滚到底，否则提示无新回复。
enum ThreadEndRefreshOutcome {
  jumpedToNewLastPage,
  scrolledToNewPosts,
  noNewReplies,
}

ThreadEndRefreshOutcome resolveThreadEndRefreshOutcome({
  required int previousReplyCount,
  required int previousPostCount,
  required int currentPage,
  required int totalPages,
  required int totalReplies,
  required int postCount,
}) {
  if (currentPage < totalPages) {
    return ThreadEndRefreshOutcome.jumpedToNewLastPage;
  }
  if (totalReplies > previousReplyCount || postCount > previousPostCount) {
    return ThreadEndRefreshOutcome.scrolledToNewPosts;
  }
  return ThreadEndRefreshOutcome.noNewReplies;
}

/// 滚动 FAB 显隐状态（用 [ValueNotifier] 更新，避免重建列表）。
class _ScrollFabVisibility {
  const _ScrollFabVisibility({
    this.showScrollToTop = false,
    this.showScrollDown = false,
    this.atPageBottom = false,
  });

  final bool showScrollToTop;
  final bool showScrollDown;
  final bool atPageBottom;
}

class ThreadDetailScreen extends ConsumerStatefulWidget {
  const ThreadDetailScreen({
    super.key,
    required this.tid,
    this.embedded = false,
    this.suppressAppBar = false,
    this.chromeBridge,
    this.onClose,
    this.onDestinationChanged,
  });
  final String tid;

  /// Whether the screen is rendered inside the forum desktop detail pane.
  final bool embedded;

  /// Hides the local AppBar when the parent renders a unified breadcrumb bar.
  final bool suppressAppBar;

  /// Publishes toolbar actions to the parent split AppBar.
  final ThreadDetailChromeBridge? chromeBridge;
  final VoidCallback? onClose;
  final ValueChanged<ThreadDestination>? onDestinationChanged;

  @override
  ConsumerState<ThreadDetailScreen> createState() => _ThreadDetailScreenState();
}

class _ThreadDetailScreenState extends ConsumerState<ThreadDetailScreen> {
  static const _maxOpenScrollRetries = 12;
  static const _locateOverlayTimeout = Duration(seconds: 2);

  final _swipeKey = GlobalKey<S1SwipePaginationState>();
  final _scrollFabVisibility = ValueNotifier(const _ScrollFabVisibility());

  /// 本屏会话的阅读进度状态与写回策略。
  final _progress = ReadingProgressTracker();
  bool _pendingInitialNavigation = false;
  bool _openScrollConsumed = false;
  bool _openScrollConsumeScheduled = false;
  int _openScrollRetryCount = 0;
  Timer? _locateOverlayTimer;
  String? _highlightPid;
  String? _shownLocateError;

  /// 用户手动翻页后为 true，此时不再消费 openScrollTarget。
  bool _manualPageChange = false;

  /// 当前页各楼 PostItem 的 key（不含 PollCard），翻页时重建。
  List<GlobalKey> _postKeys = [];

  /// 已临时展开的被屏蔽楼层 pid（不硬删键位）。
  final Set<String> _expandedBlockedPids = {};

  /// 防止连点叠加滚动动画。
  bool _scrollAnimating = false;

  /// 正在从跳转栈恢复，避免 intent 监听再次入栈或重复定位。
  bool _restoringJump = false;

  /// 多楼层分享：多选模式与跨页已选快照。
  bool _shareSelectMode = false;
  List<ShareFloorData> _shareSelectedFloors = [];

  /// 本页本地搜索（过滤 + 正文高亮）。
  bool _pageSearchOpen = false;
  String _pageSearchQuery = '';

  /// 末页触底刷新进行中，避免同一手势重复打接口。
  bool _endRefreshing = false;

  void _enterShareSelectMode(Post post, int displayFloor) {
    setState(() {
      _shareSelectMode = true;
      _pageSearchOpen = false;
      _pageSearchQuery = '';
      _shareSelectedFloors = [
        ShareFloorData(post: post, displayFloor: displayFloor),
      ];
    });
  }

  void _exitShareSelectMode() {
    setState(() {
      _shareSelectMode = false;
      _shareSelectedFloors = [];
    });
  }

  void _toggleShareFloor(Post post, int displayFloor) {
    final next = ShareFloorSelection.toggle(
      current: _shareSelectedFloors,
      post: post,
      displayFloor: displayFloor,
    );
    if (next == null) {
      S1SnackBar.show(
        context,
        message: '最多选择 ${S1Constants.shareMaxSelectedFloors} 个楼层',
      );
      return;
    }
    setState(() => _shareSelectedFloors = next);
  }

  Future<void> _generateMultiShare(PostListState state) async {
    if (_shareSelectedFloors.isEmpty) return;
    final floors = ShareFloorSelection.sortedForExport(_shareSelectedFloors);
    final includePoll = floors.any((f) => f.displayFloor == 1);
    await ref.read(postShareProvider.notifier).sharePosts(
          context: context,
          floors: floors,
          threadSubject: state.threadSubject,
          poll: includePoll ? state.poll : null,
          tid: widget.tid,
        );
  }

  @override
  void initState() {
    super.initState();
    // 切双栏 / 任意新 State 挂载时，provider 可能已有加载好的数据且不再变化，
    // build 中的 ref.listen 不会触发；首帧后主动消费已有的 openScrollTarget。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final state = ref.read(postProvider(widget.tid)).asData?.value;
      if (state == null) return;
      _maybeShowLocateError(state);
      if (_openScrollConsumeScheduled ||
          _manualPageChange ||
          _openScrollConsumed ||
          state.openScrollTarget == null) {
        return;
      }
      _openScrollConsumeScheduled = true;
      unawaited(_consumeOpenScrollTarget(state));
    });
  }

  @override
  void dispose() {
    _locateOverlayTimer?.cancel();
    widget.chromeBridge?.clear();
    _scrollFabVisibility.dispose();
    super.dispose();
  }

  void _clearLocateOverlayTimer() {
    _locateOverlayTimer?.cancel();
    _locateOverlayTimer = null;
  }

  void _resetOpenScrollConsumption() {
    _clearLocateOverlayTimer();
    _openScrollRetryCount = 0;
    _openScrollConsumed = false;
    _openScrollConsumeScheduled = false;
  }

  void _beginLocateOverlayIfNeeded() {
    _locateOverlayTimer ??= Timer(_locateOverlayTimeout, () {
      if (!mounted) return;
      _forceRevealLocateOverlay();
    });
  }

  /// 帧末调度消费 openScrollTarget；防重入，避免连续 build / 监听重复执行。
  void _scheduleConsumeOpenScrollTarget() {
    if (_openScrollConsumeScheduled ||
        _manualPageChange ||
        _openScrollConsumed) {
      return;
    }
    _openScrollConsumeScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _openScrollConsumed || _manualPageChange) {
        _openScrollConsumeScheduled = false;
        return;
      }
      final state = ref.read(postProvider(widget.tid)).asData?.value;
      if (state == null || state.openScrollTarget == null) {
        _openScrollConsumeScheduled = false;
        return;
      }
      unawaited(_consumeOpenScrollTarget(state));
    });
  }

  void _forceRevealLocateOverlay() {
    _openScrollConsumeScheduled = false;
    if (!mounted || _openScrollConsumed) return;
    _clearLocateOverlayTimer();
    setState(() {
      _openScrollConsumed = true;
      _pendingInitialNavigation = false;
      _openScrollRetryCount = 0;
    });
    ref.read(postProvider(widget.tid).notifier).clearOpenScrollTarget();
    unawaited(_flushProgressAfterProgrammaticScroll(allowAtBottom: false));
  }

  bool _showLocateOverlay(PostListState state) {
    return !_openScrollConsumed &&
        (state.openScrollTarget != null || _pendingInitialNavigation);
  }

  /// 记录阅读进度：写库 + 刷新历史列表（使列表卡片/历史页/资料计数实时更新）。
  /// readCount 只在本次进入详情页首帧 +1（isNewVisit 由 [_progress] 的
  /// `hasRecordedInitialVisit` 守卫）。
  ///
  /// 写回当前视口页内楼层；绝对进度高水位由 [ReadingHistoryService.updateProgress] 保证只增不减。
  void _recordProgress(PostListState state, {int? floorInPage}) {
    if (_pendingInitialNavigation) {
      return;
    }
    final settings = ref.read(settingsProvider);
    final auth = ref.read(authStateProvider);
    if (!shouldRecordReadingProgress(settings, auth)) {
      return;
    }
    // Prefer the caller-provided / last visible floor. Never fall back to
    // `posts.length` (that permanently wrote "page end" as fake progress).
    final resolvedFloor = floorInPage ?? _progress.lastRecordedFloorInPage ?? 1;
    if (!_progress.shouldWrite(
      currentPage: state.currentPage,
      currentFloorInPage: resolvedFloor,
    )) {
      return;
    }
    ref.read(readingHistoryServiceProvider).updateProgress(
          tid: widget.tid,
          page: state.currentPage,
          floorInPage: resolvedFloor,
          subject: state.threadSubject ?? '',
          author: state.posts.isNotEmpty ? state.posts.first.author : '',
          fid: state.threadFid ?? '',
          totalPages: state.totalPages,
          totalReplies: state.totalReplies,
          perPage: state.perPage,
          isNewVisit: !_progress.hasRecordedInitialVisit,
        );
    _progress.markRecorded(
      page: state.currentPage,
      floorInPage: resolvedFloor,
    );
    final record =
        ref.read(readingHistoryServiceProvider).getRecord(widget.tid);
    if (record != null) {
      ref.read(readingHistoryProvider.notifier).upsert(record);
    }
  }

  int _resolveFloorInPage({
    required int? leading,
    required int postCount,
    required bool atBottom,
    int minFloorInPage = 1,
  }) {
    return resolveFloorInPageForProgress(
      leadingIndex: leading ?? 0,
      postCount: postCount,
      atPageBottom: atBottom,
      minFloorInPage: minFloorInPage,
    );
  }

  /// 阅读进度 / 翻页楼层记忆写回契约：
  /// - 手指滑动列表：[ScrollEndNotification] 时等一个 [endOfFrame] 后写回
  ///   （[_onScrollEndRecordProgress]），让 lazy list 末尾条目完成布局。
  /// - 代码 [jumpTo] / 定位 / FAB 滚动：不保证触发 ScrollEnd，定位完成后须显式
  ///   调用 [_flushProgressAfterProgrammaticScroll]。
  void _maybeRecordVisibleFloor(
    PostListState state, {
    bool allowAtBottom = true,
  }) {
    final atBottom = allowAtBottom && _scrollFabVisibility.value.atPageBottom;
    final leading = ScrollFloorNavigator.findLeadingVisiblePostIndex(
      postKeys: _postKeys,
    );
    if (leading == null && !atBottom) return;

    final viewportFloor = _resolveFloorInPage(
      leading: leading,
      postCount: state.posts.length,
      atBottom: atBottom,
    );
    _progress.rememberFloor(
      page: state.currentPage,
      floorInPage: viewportFloor,
    );

    final floorInPage = _resolveVisibleFloorInPage(
      state,
      leading: leading,
      atBottom: atBottom,
    );
    if (floorInPage == null) return;
    _recordProgress(state, floorInPage: floorInPage);
  }

  void _flushProgressBeforeLeave() {
    final state = ref.read(postProvider(widget.tid)).asData?.value;
    if (state == null) return;
    _maybeRecordVisibleFloor(state);
  }

  Future<void> _flushProgressAfterProgrammaticScroll({
    bool allowAtBottom = true,
  }) async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    final data = ref.read(postProvider(widget.tid)).asData?.value;
    if (data == null) return;
    _maybeRecordVisibleFloor(data, allowAtBottom: allowAtBottom);
  }

  /// 当前视口页内楼层（1-based），不含进度高水位抬升；供翻页记忆用。
  int? _resolveViewportFloorInPage(PostListState state) {
    if (state.posts.isEmpty) return null;
    final leading = ScrollFloorNavigator.findLeadingVisiblePostIndex(
      postKeys: _postKeys,
    );
    final atBottom = _scrollFabVisibility.value.atPageBottom;
    if (leading == null && !atBottom) return null;
    return _resolveFloorInPage(
      leading: leading,
      postCount: state.posts.length,
      atBottom: atBottom,
    );
  }

  int? _resolveVisibleFloorInPage(
    PostListState state, {
    int? leading,
    bool? atBottom,
  }) {
    if (state.posts.isEmpty) return null;
    final resolvedLeading = leading ??
        ScrollFloorNavigator.findLeadingVisiblePostIndex(postKeys: _postKeys);
    final resolvedAtBottom =
        atBottom ?? _scrollFabVisibility.value.atPageBottom;
    if (resolvedLeading == null && !resolvedAtBottom) return null;

    final minFloor = _progress.minProgressFloorInPage(
      currentPage: state.currentPage,
      perPage: state.perPage,
      persistedLastReadFloor: ref
          .read(readingHistoryServiceProvider)
          .getRecord(widget.tid)
          ?.lastReadFloor,
    );

    return _resolveFloorInPage(
      leading: resolvedLeading,
      postCount: state.posts.length,
      atBottom: resolvedAtBottom,
      minFloorInPage: minFloor,
    );
  }

  Future<void> _consumeOpenScrollTarget(PostListState state) async {
    if (_manualPageChange || _openScrollConsumed) {
      _openScrollConsumeScheduled = false;
      return;
    }
    final target = state.openScrollTarget;
    if (target == null) {
      _openScrollConsumeScheduled = false;
      return;
    }

    _pendingInitialNavigation = true;
    _beginLocateOverlayIfNeeded();
    if (_postKeys.length != state.posts.length) {
      setState(() {
        _postKeys = List.generate(state.posts.length, (_) => GlobalKey());
      });
    } else if (mounted) {
      setState(() {});
    }
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) {
      _openScrollConsumeScheduled = false;
      return;
    }

    final ok = await _applyOpenScrollTarget(state, target);
    if (!mounted) {
      _openScrollConsumeScheduled = false;
      return;
    }

    if (ok) {
      _openScrollConsumed = true;
      // Clear the progress gate before notifying listeners (clearOpenScrollTarget).
      _pendingInitialNavigation = false;
      _openScrollRetryCount = 0;
      _clearLocateOverlayTimer();
      _openScrollConsumeScheduled = false;
      if (mounted) setState(() {});
      ref.read(postProvider(widget.tid).notifier).clearOpenScrollTarget();
      await _flushProgressAfterProgrammaticScroll(
        allowAtBottom: target is ScrollToPageTop,
      );
    } else {
      _openScrollRetryCount++;
      if (_openScrollRetryCount >= _maxOpenScrollRetries) {
        _openScrollConsumeScheduled = false;
        _forceRevealLocateOverlay();
        return;
      }
      // 懒列表尚未构建目标楼：短暂等待后重试。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _openScrollConsumed || _manualPageChange) {
          _openScrollConsumeScheduled = false;
          return;
        }
        unawaited(_consumeOpenScrollTarget(state));
      });
    }
  }

  Future<bool> _applyOpenScrollTarget(
    PostListState state,
    OpenScrollTarget target,
  ) async {
    switch (target) {
      case ScrollToPageTop():
        await _scrollToTopImpl();
        return true;
      case ScrollToPid(:final pid, :final highlight):
        if (highlight) {
          setState(() => _highlightPid = pid);
        }
        final index = state.posts.indexWhere((p) => p.pid == pid);
        if (index < 0) return true;
        _scheduleEnsurePostKeys(state.posts.length);
        await WidgetsBinding.instance.endOfFrame;
        // 与 findLeadingVisiblePostIndex / 下一楼共用 revealAlignment，
        // 避免恢复后抓拍 leading 楼偏低、翻页记忆被写低。
        return ScrollFloorNavigator.scrollToIndex(
          postKeys: _postKeys,
          index: index,
        );
      case ScrollToFloor(:final absoluteFloor):
        final index = floorToPageIndex(
          absoluteFloor: absoluteFloor,
          page: state.currentPage,
          perPage: state.perPage,
          postCount: state.posts.length,
        );
        _scheduleEnsurePostKeys(state.posts.length);
        await WidgetsBinding.instance.endOfFrame;
        return ScrollFloorNavigator.scrollToIndex(
          postKeys: _postKeys,
          index: index,
        );
    }
  }

  void _maybeShowLocateError(PostListState state) {
    final message = state.locateError;
    if (message == null || message.isEmpty) return;
    if (_shownLocateError == message) return;
    _shownLocateError = message;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      S1SnackBar.show(context, message: message);
    });
  }

  void _onScrollMetricsChanged(S1ScrollMetrics metrics) {
    final fab = _scrollFabVisibility.value;
    final showTop = S1FabLayout.shouldShowScrollToTop(
      metrics: metrics,
      currentlyShowing: fab.showScrollToTop,
    );
    final showDown = S1FabLayout.shouldShowScrollDown(
      metrics: metrics,
      currentlyShowing: fab.showScrollDown,
    );
    final atBottom = S1FabLayout.isAtPageBottom(
      metrics: metrics,
      currentlyAtBottom: fab.atPageBottom,
    );
    if (showTop != fab.showScrollToTop ||
        showDown != fab.showScrollDown ||
        atBottom != fab.atPageBottom) {
      _scrollFabVisibility.value = _ScrollFabVisibility(
        showScrollToTop: showTop,
        showScrollDown: showDown,
        atPageBottom: atBottom,
      );
    }
  }

  Future<void> _onScrollEndRecordProgress() async {
    // Finger-driven list scroll; programmatic jumps use
    // [_flushProgressAfterProgrammaticScroll] instead.
    // Wait one frame so lazy-list items near the viewport edge finish layout
    // before we probe their RenderObject positions.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    final data = ref.read(postProvider(widget.tid)).asData?.value;
    if (data == null) return;
    _maybeRecordVisibleFloor(data);
  }

  void _scrollToTop() {
    unawaited(_runScrollAction(_scrollToTopImpl));
  }

  void _scrollToBottom() {
    unawaited(_runScrollAction(_scrollToBottomImpl));
  }

  Future<void> _scrollToTopImpl() async {
    await _swipeKey.currentState?.scrollToTop();
    await _flushProgressAfterProgrammaticScroll();
  }

  Future<void> _scrollToBottomImpl() async {
    await _swipeKey.currentState?.scrollToBottom();
    await _flushProgressAfterProgrammaticScroll();
  }

  Future<void> _runScrollAction(Future<void> Function() action) async {
    if (_scrollAnimating) return;
    _scrollAnimating = true;
    try {
      await action();
    } finally {
      _scrollAnimating = false;
    }
  }

  /// 保证 [_postKeys] 长度与当前页楼层数一致（在帧末调用，避免 build 期间副作用）。
  void _scheduleEnsurePostKeys(int count) {
    if (_postKeys.length == count) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_postKeys.length == count) return;
      setState(() {
        _postKeys = List.generate(count, (_) => GlobalKey());
      });
    });
  }

  /// 单击「下一楼」：滚至下一楼靠上展示；已是末楼则滚到页底。
  void _scrollToNextFloor() {
    unawaited(
      _runScrollAction(
        () async {
          await ScrollFloorNavigator.scrollToNextFloor(
            postKeys: _postKeys,
            onAtLastFloor: () => unawaited(_scrollToBottomImpl()),
          );
          await _flushProgressAfterProgrammaticScroll();
        },
      ),
    );
  }

  /// 翻页失败时明确告知用户：页码与路由都停在原页，避免误以为翻页没生效。
  ///
  /// 三槽 PageView 失败后必须复位回中心槽，否则滑动路径会把用户留在「新页
  /// 空白槽位 + 旧页内容」的状态，正是 #52 的反面。
  void _handlePageLoadFailed(int page) {
    if (!mounted) return;
    setState(() {
      _manualPageChange = true;
      _openScrollConsumed = true;
      _pendingInitialNavigation = false;
    });
    _swipeKey.currentState?.syncAfterExternalPageChange();
    S1SnackBar.show(context, message: '第 $page 页加载失败，请稍后重试');
  }

  Future<void> _goToPage(int page, {bool scrollToBottom = false}) async {
    final before = ref.read(postProvider(widget.tid)).asData?.value;
    if (before != null &&
        before.posts.isNotEmpty &&
        before.currentPage != page) {
      final floor = _resolveViewportFloorInPage(before) ??
          _progress.pageFloorMemory[before.currentPage] ??
          (_progress.lastRecordedPage == before.currentPage
              ? _progress.lastRecordedFloorInPage
              : null) ??
          1;
      _progress.rememberFloor(page: before.currentPage, floorInPage: floor);
    }

    final hasPageQuery = PageSearch.normalizeQuery(_pageSearchQuery).isNotEmpty;
    final rememberedFloor = (scrollToBottom || hasPageQuery)
        ? null
        : _progress.pageFloorMemory[page];
    final ppp = (before != null && before.perPage > 0)
        ? before.perPage
        : S1Constants.postsPerPageFallback;

    // 作废上一页 FAB 状态，避免残留 atPageBottom 在新页误记末楼。
    _scrollFabVisibility.value = const _ScrollFabVisibility();

    setState(() {
      _manualPageChange = rememberedFloor == null;
      _openScrollConsumed = rememberedFloor == null;
      _highlightPid = null;
      _postKeys = [];
    });
    if (rememberedFloor != null) {
      _resetOpenScrollConsumption();
      final ok =
          await ref.read(postProvider(widget.tid).notifier).restoreToFloor(
                page: page,
                absoluteFloor: (page - 1) * ppp + rememberedFloor,
              );
      if (!ok) {
        _handlePageLoadFailed(page);
        return;
      }
    } else {
      final ok =
          await ref.read(postProvider(widget.tid).notifier).goToPage(page);
      if (!ok) {
        _handlePageLoadFailed(page);
        return;
      }
    }
    if (!mounted) return;
    _swipeKey.currentState?.syncAfterExternalPageChange();
    final destination = ThreadPage(widget.tid, page);
    if (widget.onDestinationChanged != null) {
      widget.onDestinationChanged!(destination);
    } else {
      context.replace(ThreadRouteCodec.encodePath(destination));
    }
    final loaded = ref.read(postProvider(widget.tid)).asData?.value;
    if (loaded != null) {
      final maxFloor = loaded.posts.isEmpty ? 1 : loaded.posts.length;
      final floorInPage =
          scrollToBottom ? maxFloor : (rememberedFloor ?? 1).clamp(1, maxFloor);
      if (scrollToBottom && loaded.posts.isNotEmpty) {
        _progress.rememberFloor(page: page, floorInPage: maxFloor);
      } else if (rememberedFloor != null) {
        _progress.rememberFloor(page: page, floorInPage: floorInPage);
      }
      _recordProgress(loaded, floorInPage: floorInPage);
    }
    if (scrollToBottom) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      await _scrollToBottomImpl();
    }
  }

  Future<void> _goToLatest() async {
    final state = ref.read(postProvider(widget.tid)).asData?.value;
    if (state == null) return;
    _captureInThreadJump();
    if (state.currentPage != state.totalPages) {
      await _goToPage(state.totalPages, scrollToBottom: true);
    } else {
      await ref.read(postProvider(widget.tid).notifier).refresh();
      if (!mounted) return;
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      await _scrollToBottomImpl();
    }
  }

  /// 末端主动上划 / 左滑：刷新当前页；有新页则翻至下一页页首，同页有新楼则滚至首个新楼。
  Future<void> _refreshFromEnd() async {
    if (_endRefreshing || _shareSelectMode) return;
    _endRefreshing = true;
    try {
      final before = ref.read(postProvider(widget.tid)).asData?.value;
      if (before == null) return;

      await S1Haptics.wrapRefresh(
        () => ref.read(postProvider(widget.tid).notifier).refresh(),
      );
      if (!mounted) return;

      final after = ref.read(postProvider(widget.tid)).asData?.value;
      if (after == null) return;

      final outcome = resolveThreadEndRefreshOutcome(
        previousReplyCount: before.totalReplies,
        previousPostCount: before.posts.length,
        currentPage: after.currentPage,
        totalPages: after.totalPages,
        totalReplies: after.totalReplies,
        postCount: after.posts.length,
      );
      switch (outcome) {
        case ThreadEndRefreshOutcome.jumpedToNewLastPage:
          if (after.posts.length > before.posts.length) {
            final firstNewIndex =
                before.posts.length.clamp(0, after.posts.length - 1);
            _scheduleEnsurePostKeys(after.posts.length);
            await WidgetsBinding.instance.endOfFrame;
            if (!mounted) return;
            await ScrollFloorNavigator.scrollToIndex(
              postKeys: _postKeys,
              index: firstNewIndex,
            );
            await _flushProgressAfterProgrammaticScroll(allowAtBottom: false);
          } else {
            final nextPage = (after.currentPage + 1).clamp(1, after.totalPages);
            await _goToPage(nextPage);
          }
        case ThreadEndRefreshOutcome.scrolledToNewPosts:
          final firstNewIndex =
              before.posts.length.clamp(0, after.posts.length - 1);
          _scheduleEnsurePostKeys(after.posts.length);
          await WidgetsBinding.instance.endOfFrame;
          if (!mounted) return;
          await ScrollFloorNavigator.scrollToIndex(
            postKeys: _postKeys,
            index: firstNewIndex,
          );
          await _flushProgressAfterProgrammaticScroll(allowAtBottom: false);
        case ThreadEndRefreshOutcome.noNewReplies:
          S1SnackBar.show(context, message: '已经到底');
      }
    } finally {
      _endRefreshing = false;
      _swipeKey.currentState?.resetBoundaryFeedback();
    }
  }

  void _toggleThreadPin(BuildContext context, {String? subject}) {
    S1Haptics.selection();
    final notifier = ref.read(pinnedThreadsProvider.notifier);
    final isPinned = notifier.isPinned(widget.tid);
    if (isPinned) {
      notifier.unpin(widget.tid);
      S1SnackBar.show(context, message: '已取消置顶');
      return;
    }
    final title = subject?.trim().isNotEmpty == true
        ? subject!.trim()
        : '帖子 ${widget.tid}';
    final replies =
        ref.read(postProvider(widget.tid)).asData?.value.totalReplies;
    final ok = notifier.pin(
      tid: widget.tid,
      title: title,
      replies: replies,
    );
    if (ok) {
      S1SnackBar.show(context, message: '已钉在首页');
    } else {
      S1SnackBar.show(
        context,
        message: '首页置顶已满（10 条），请先移除一条',
      );
    }
  }

  bool _showsPollOnPage(PostListState state) =>
      state.currentPage == 1 &&
      state.poll != null &&
      PageSearch.normalizeQuery(_pageSearchQuery).isEmpty;

  List<({Post post, int originalIndex})> _visiblePosts(PostListState state) {
    final q = PageSearch.normalizeQuery(_pageSearchQuery);
    if (q.isEmpty) {
      return [
        for (var i = 0; i < state.posts.length; i++)
          (post: state.posts[i], originalIndex: i),
      ];
    }
    final floorOffset = (state.currentPage - 1) * state.perPage;
    final out = <({Post post, int originalIndex})>[];
    for (var i = 0; i < state.posts.length; i++) {
      final post = state.posts[i];
      final displayFloor = floorOffset + i + 1;
      final fields = [
        post.author,
        '${post.floor}',
        '$displayFloor',
        PostPlainText.fromMessage(post.message),
      ];
      if (fields.any((f) => PageSearch.matchesQuery(f, q))) {
        out.add((post: post, originalIndex: i));
      }
    }
    return out;
  }

  int _detailContentCount(
    PostListState state,
    List<({Post post, int originalIndex})> visible,
  ) =>
      visible.length + (_showsPollOnPage(state) ? 1 : 0);

  int _detailItemCount(
    PostListState state,
    List<({Post post, int originalIndex})> visible,
  ) =>
      _detailContentCount(state, visible) + 1;

  Future<void> _openCompose(
    PostListState state, {
    Post? replyTo,
    int? displayFloor,
  }) async {
    if (!ref.read(authStateProvider).isLoggedIn) {
      await context.push('/login');
      return;
    }
    if (!state.allowReply) {
      S1SnackBar.show(context, message: '该主题已关闭回复');
      return;
    }

    String? quoteSnapshotId;
    if (replyTo != null) {
      quoteSnapshotId = QuoteSnapshotStore.put(
        replyTo,
        displayFloor: displayFloor ?? replyTo.floor,
      );
    }

    final query = StringBuffer(
      '/compose?tid=${widget.tid}&fid=${state.threadFid ?? ''}',
    );
    final subject = state.threadSubject?.trim();
    if (subject != null && subject.isNotEmpty) {
      query.write('&subject=${Uri.encodeQueryComponent(subject)}');
    }
    if (quoteSnapshotId != null) {
      query.write('&quoteSnapshotId=$quoteSnapshotId');
    }
    if (replyTo != null) {
      query.write('&reppost=${replyTo.pid}');
    }

    final result = await context.push<ReplySubmitResult>(query.toString());
    if (!mounted || result == null || !result.isSuccess) return;
    await _afterReplySubmitted(result, state);
    if (mounted) {
      S1SnackBar.show(
        context,
        message: '回复成功',
        feedback: S1SnackBarFeedback.success,
      );
    }
  }

  Future<void> _openEdit(PostListState state, Post post) async {
    final auth = ref.read(authStateProvider);
    if (!auth.isLoggedIn || auth.user?.uid != post.authorId) return;
    final fid = state.threadFid;
    if (fid == null || fid.isEmpty) return;
    final editQuery = StringBuffer(
      '/thread/${widget.tid}/post/${post.pid}/edit'
      '?fid=${Uri.encodeQueryComponent(fid)}'
      '&page=${state.currentPage}'
      '&first=${post.isFirst ? '1' : '0'}',
    );
    final threadSubject = state.threadSubject?.trim();
    if (threadSubject != null && threadSubject.isNotEmpty) {
      editQuery.write(
        '&subject=${Uri.encodeQueryComponent(threadSubject)}',
      );
    }
    final result = await context.push<EditPostSubmitResult>(
      editQuery.toString(),
      extra: EditPostRouteExtra(
        attachImageUrls: extractAttachImageUrls(post.message),
      ),
    );
    if (!mounted || result == null || !result.isSuccess) return;
    await ref.read(postProvider(widget.tid).notifier).refresh();
    if (mounted) {
      S1SnackBar.show(
        context,
        message: '编辑成功',
        feedback: S1SnackBarFeedback.success,
      );
    }
  }

  Future<void> _openRateDialog(Post post) async {
    if (!ref.read(authStateProvider).isLoggedIn) {
      await context.push('/login');
      return;
    }
    await showRateDialog(
      context,
      ref,
      tid: widget.tid,
      pid: post.pid,
    );
  }

  Future<void> _openRateLog(Post post) async {
    final notifier = ref.read(threadRateLogsProvider(widget.tid).notifier);
    final key = (widget.tid, post.pid);
    final ok = await notifier.ensureRateLog(post.pid);
    if (!mounted) return;
    if (!ok) {
      S1SnackBar.error(context, message: '加载评分失败，请稍后重试');
      return;
    }
    final log = ref.read(rateLogProvider(key));
    if (log == null || log.isEmpty) {
      S1SnackBar.show(context, message: '该楼暂无评分记录');
    }
  }

  Future<void> _openReportDialog(Post post, PostListState state) async {
    if (!ref.read(authStateProvider).isLoggedIn) return;
    await showReportDialog(
      context,
      ref,
      tid: widget.tid,
      pid: post.pid,
      fid: state.threadFid,
      page: state.currentPage,
    );
  }

  Future<void> _afterReplySubmitted(
    ReplySubmitResult result,
    PostListState state,
  ) async {
    final notifier = ref.read(postProvider(widget.tid).notifier);
    setState(() {
      _manualPageChange = false;
    });
    _resetOpenScrollConsumption();
    if (result.pid != null && result.pid!.isNotEmpty) {
      await notifier.locatePid(result.pid!);
    } else {
      await notifier.goToPage(state.totalPages);
    }
  }

  Widget _buildDetailItem(
    BuildContext context,
    PostListState state,
    List<({Post post, int originalIndex})> visible,
    int index,
  ) {
    if (index >= _detailContentCount(state, visible)) {
      return S1ListBoundaryFooter(
        kind: pagedBoundaryKind(
          currentPage: state.currentPage,
          totalPages: state.totalPages,
        ),
        refreshHint: state.currentPage >= state.totalPages,
      );
    }

    if (_showsPollOnPage(state) && index == 1) {
      return RepaintBoundary(
        key: ValueKey('poll-${widget.tid}'),
        child: PollCard(poll: state.poll!, tid: widget.tid),
      );
    }

    final visibleIndex =
        _showsPollOnPage(state) && index > 1 ? index - 1 : index;
    final entry = visible[visibleIndex];
    final post = entry.post;
    final postIndex = entry.originalIndex;
    final highlightPid = _highlightPid ??
        switch (state.openScrollTarget) {
          ScrollToPid(:final pid, :final highlight) when highlight => pid,
          _ => null,
        };

    final postKey = postIndex < _postKeys.length ? _postKeys[postIndex] : null;

    final floorOffset = (state.currentPage - 1) * state.perPage;
    final displayFloor = floorOffset + postIndex + 1;
    final pageQuery = PageSearch.normalizeQuery(_pageSearchQuery);

    return _ThreadDetailPostTile(
      key: ValueKey(post.pid),
      postKey: postKey,
      post: post,
      tid: widget.tid,
      state: state,
      displayFloor: displayFloor,
      isHighlighted: highlightPid != null && post.pid == highlightPid,
      isExpandedBlocked: _expandedBlockedPids.contains(post.pid),
      shareSelectMode: _shareSelectMode,
      isShareSelected:
          ShareFloorSelection.containsPid(_shareSelectedFloors, post.pid),
      highlightQuery: pageQuery.isEmpty ? null : pageQuery,
      onExpandBlocked: () {
        setState(() => _expandedBlockedPids.add(post.pid));
      },
      onFilterByAuthor: () {
        _progress.clearPageFloorMemory();
        ref.read(postProvider(widget.tid).notifier).filterByAuthor(
              post.authorId,
              post.author,
            );
        _scrollToTop();
      },
      onReply: state.allowReply
          ? () => _openCompose(
                state,
                replyTo: post,
                displayFloor: displayFloor,
              )
          : null,
      onShare: () => ref.read(postShareProvider.notifier).share(
            context: context,
            post: post,
            displayFloor: displayFloor,
            threadSubject: state.threadSubject,
            poll: displayFloor == 1 ? state.poll : null,
            tid: widget.tid,
          ),
      onMultiShare: () => _enterShareSelectMode(post, displayFloor),
      onShareSelectToggle: () => _toggleShareFloor(post, displayFloor),
      onEdit: () => _openEdit(state, post),
      onRate: () => _openRateDialog(post),
      onViewRates: () => _openRateLog(post),
      onAddToBlacklist: () => _confirmAddToBlacklist(post),
      onReport: () => _openReportDialog(post, state),
    );
  }

  Future<void> _confirmAddToBlacklist(Post post) async {
    final confirmed = await showS1ConfirmDialog(
      context,
      title: '加入黑名单',
      content: '将「${post.author}」加入本地黑名单？\n'
          '默认屏蔽其主题列表与帖内楼层。',
      confirmLabel: '加入',
      destructive: true,
    );
    if (!confirmed || !mounted) return;

    ref.read(blacklistProvider.notifier).upsert(
          uid: post.authorId,
          username: post.author,
          scope: BlacklistRecord.defaultScopes,
        );
    if (!mounted) return;
    S1SnackBar.show(context, message: '已加入黑名单');
  }

  void _showFullTitle(BuildContext context, String title) {
    showThreadFullTitleSheet(context, title);
  }

  void _publishChromeBridge({
    required PostListState? state,
    required bool isLoggedIn,
  }) {
    final bridge = widget.chromeBridge;
    if (bridge == null) return;
    final currentPage = state?.currentPage ?? 1;
    final totalPages = state?.totalPages ?? 1;
    bridge.publish(
      ThreadDetailChromeSnapshot(
        pageSearchOpen: _pageSearchOpen,
        shareSelectMode: _shareSelectMode,
        isPinned: ref.read(
          pinnedThreadsProvider.select(
            (list) => list.any((t) => t.tid == widget.tid),
          ),
        ),
        browserUrl: state == null
            ? null
            : ApiConfig.threadBrowserUrl(
                tid: widget.tid,
                page: state.currentPage,
              ),
        postListDensity: ref.read(settingsProvider).postListDensity,
        onRefresh: () => ref.read(postProvider(widget.tid).notifier).refresh(),
        onTogglePageSearch: () {
          setState(() {
            _pageSearchOpen = !_pageSearchOpen;
            if (!_pageSearchOpen) _pageSearchQuery = '';
          });
        },
        onGoToLatest: () => unawaited(_goToLatest()),
        onTogglePin: () => _toggleThreadPin(
          context,
          subject: state?.threadSubject,
        ),
        onPostListDensityChanged: (density) =>
            ref.read(settingsProvider.notifier).setPostListDensity(density),
        onPrevPage: currentPage > 1
            ? () => unawaited(_goToPage(currentPage - 1))
            : null,
        onNextPage: currentPage < totalPages
            ? () => unawaited(_goToPage(currentPage + 1))
            : null,
        canPrevPage: currentPage > 1,
        canNextPage: currentPage < totalPages,
      ),
    );
  }

  Widget _buildWidthConstrainedChild(Widget child) {
    if (widget.embedded) {
      return S1ReadingColumn(showPaneGutter: true, child: child);
    }
    return S1ContentWidth(
      mode: S1ContentWidthMode.reading,
      child: child,
    );
  }

  Widget _buildLoadingBody() {
    return const S1AsyncListLoading(
      child: PostItemSkeletonList(),
    );
  }

  Widget _buildPostPageList(
    ScrollController scrollController,
    PostListState state,
    List<({Post post, int originalIndex})> visible,
    bool hasPageQuery,
  ) {
    const physics = AlwaysScrollableScrollPhysics();
    if (state.posts.isEmpty) {
      return ListView(
        controller: scrollController,
        physics: physics,
        children: const [
          SizedBox(height: 48),
          Center(child: Text('暂无回复')),
        ],
      );
    }
    if (visible.isEmpty && hasPageQuery) {
      return ListView(
        controller: scrollController,
        physics: physics,
        children: const [
          SizedBox(height: 48),
          Center(child: Text('本页无匹配回复')),
        ],
      );
    }
    final isCompactDensity = ref.watch(
      settingsProvider.select((s) => s.postListDensity == ListDensity.compact),
    );
    return ListView.builder(
      controller: scrollController,
      physics: physics,
      scrollCacheExtent: S1FabLayout.threadDetailScrollCacheExtent,
      padding: S1FabLayout.threadDetailScrollBottomPaddingFor(
        compact: isCompactDensity,
      ),
      itemCount: _detailItemCount(state, visible),
      itemBuilder: (context, index) => _buildDetailItem(
        context,
        state,
        visible,
        index,
      ),
    );
  }

  /// 抓拍当前阅读位并压入跳转栈；无可用页码时跳过（首屏 ?pid= 不入栈）。
  void _captureInThreadJump() {
    final state = ref.read(postProvider(widget.tid)).asData?.value;
    final page = state?.currentPage ?? _progress.lastRecordedPage;
    if (page == null) return;

    final perPage = state?.perPage ?? S1Constants.postsPerPageFallback;
    final leading = (state != null && state.posts.isNotEmpty)
        ? ScrollFloorNavigator.findLeadingVisiblePostIndex(postKeys: _postKeys)
        : null;
    final floorInPage = leading != null
        ? leading + 1
        : (_progress.lastRecordedFloorInPage ?? 1);
    ref.read(inThreadJumpStackProvider(widget.tid).notifier).push(
          InThreadJumpSnapshot(
            page: page,
            absoluteFloor: (page - 1) * perPage + floorInPage,
          ),
        );
  }

  Future<void> _restoreInThreadJump() async {
    if (_restoringJump) return;
    final stack = ref.read(inThreadJumpStackProvider(widget.tid).notifier);
    final snap = stack.top;
    if (snap == null) return;
    setState(() {
      _restoringJump = true;
      _manualPageChange = false;
      _highlightPid = null;
    });
    _resetOpenScrollConsumption();
    try {
      final ok =
          await ref.read(postProvider(widget.tid).notifier).restoreToFloor(
                page: snap.page,
                absoluteFloor: snap.absoluteFloor,
              );
      if (!ok || !mounted) return;
      stack.pop();
      _swipeKey.currentState?.syncAfterExternalPageChange();
      final destination = ThreadPage(widget.tid, snap.page);
      if (widget.onDestinationChanged != null) {
        widget.onDestinationChanged!(destination);
      } else {
        context.replace(ThreadRouteCodec.encodePath(destination));
      }
    } finally {
      if (mounted) {
        setState(() => _restoringJump = false);
      } else {
        _restoringJump = false;
      }
    }
  }

  /// 系统返回：多选分享优先退出；有跳转栈则恢复，否则交由路由弹出。
  Future<bool> _onSystemBack() async {
    if (_shareSelectMode) {
      _exitShareSelectMode();
      return true;
    }
    if (ref.read(inThreadJumpStackProvider(widget.tid)).isNotEmpty) {
      await _restoreInThreadJump();
      return true;
    }
    _flushProgressBeforeLeave();
    return false;
  }

  /// 同 tid 站内 `replace(?pid=)` 不 remount；需跟随路由 intent 再定位。
  void _onOpenIntentChanged(
    ThreadOpenIntent? previous,
    ThreadOpenIntent? next,
  ) {
    if (_restoringJump) return;
    if (next == null || next.mode != ThreadOpenMode.post) return;
    final pid = next.pid;
    if (pid == null || pid.isEmpty) return;
    if (previous?.mode == ThreadOpenMode.post && previous?.pid == pid) {
      return;
    }
    // 抓拍由 openInternalLocation 在 replace 前完成（避免 remount 丢栈）。
    // Intent override 在 ProviderScope.build 中更新；不可同步改 postProvider。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {
        _manualPageChange = false;
        _highlightPid = null;
      });
      _resetOpenScrollConsumption();
      unawaited(ref.read(postProvider(widget.tid).notifier).locatePid(pid));
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<ThreadOpenIntent?>(
      threadOpenIntentProvider(widget.tid),
      _onOpenIntentChanged,
    );
    ref.listen<AsyncValue<PostListState>>(postProvider(widget.tid),
        (previous, next) {
      next.whenData((state) {
        _maybeShowLocateError(state);
        if (!_openScrollConsumed && state.openScrollTarget != null) {
          _scheduleConsumeOpenScrollTarget();
        }
      });
    });

    final postsAsync = ref.watch(postProvider(widget.tid));
    final jumpStack = ref.watch(inThreadJumpStackProvider(widget.tid));
    final isLoggedIn = ref.watch(
      authStateProvider.select((auth) => auth.isLoggedIn),
    );
    _publishChromeBridge(
      state: postsAsync.asData?.value,
      isLoggedIn: isLoggedIn,
    );

    final showEmbeddedBack = !widget.suppressAppBar &&
        !_shareSelectMode &&
        (jumpStack.isNotEmpty ||
            (!widget.embedded && widget.onClose != null) ||
            context.canPop());

    final scaffold = Scaffold(
      appBar: widget.suppressAppBar
          ? null
          : AppBar(
              elevation: 0,
              leading: _shareSelectMode
                  ? IconButton(
                      tooltip: '取消',
                      onPressed: _exitShareSelectMode,
                      icon: const Icon(Icons.close),
                    )
                  : showEmbeddedBack
                      ? IconButton(
                          tooltip: jumpStack.isNotEmpty
                              ? '返回上一位置'
                              : (widget.onClose != null ? '返回主题列表' : '返回'),
                          onPressed: () {
                            if (jumpStack.isNotEmpty) {
                              unawaited(_restoreInThreadJump());
                              return;
                            }
                            if (widget.onClose != null) {
                              _flushProgressBeforeLeave();
                              widget.onClose!();
                              return;
                            }
                            if (context.canPop()) {
                              _flushProgressBeforeLeave();
                              context.pop();
                            }
                          },
                          icon: const Icon(Icons.arrow_back),
                        )
                      : null,
              title: _shareSelectMode
                  ? Text(
                      '已选 ${_shareSelectedFloors.length}/${S1Constants.shareMaxSelectedFloors}',
                    )
                  : postsAsync.whenOrNull(
                        data: (s) => s.threadSubject != null
                            ? S1ClickRegion(
                                semanticLabel: '查看完整标题：${s.threadSubject!}',
                                onTap: () =>
                                    _showFullTitle(context, s.threadSubject!),
                                child: Text(
                                  s.threadSubject!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              )
                            : null,
                      ) ??
                      const Text('加载中…'),
              actions: _shareSelectMode
                  ? [
                      TextButton(
                        onPressed: _exitShareSelectMode,
                        child: const Text('取消'),
                      ),
                    ]
                  : [
                      FavoriteBookmarkButton(
                        type: FavoriteType.thread,
                        id: widget.tid,
                      ),
                      AppBarMoreMenu(
                        onRefresh: () => ref
                            .read(postProvider(widget.tid).notifier)
                            .refresh(),
                        onPageSearch: () {
                          setState(() {
                            _pageSearchOpen = !_pageSearchOpen;
                            if (!_pageSearchOpen) _pageSearchQuery = '';
                          });
                        },
                        pageSearchOpen: _pageSearchOpen,
                        onGoToLatest: _goToLatest,
                        isPinned: ref.watch(
                          pinnedThreadsProvider.select(
                            (list) => list.any((t) => t.tid == widget.tid),
                          ),
                        ),
                        onTogglePin: () => _toggleThreadPin(
                          context,
                          subject: postsAsync.asData?.value.threadSubject,
                        ),
                        browserUrl: ApiConfig.threadBrowserUrl(
                          tid: widget.tid,
                          page: postsAsync.asData?.value.currentPage ?? 1,
                        ),
                        postListDensity: ref.watch(
                          settingsProvider.select((s) => s.postListDensity),
                        ),
                        onPostListDensityChanged: (density) => ref
                            .read(settingsProvider.notifier)
                            .setPostListDensity(density),
                      ),
                    ],
            ),
      // index-based scroll (pid / floor) can run against live GlobalKeys.
      // `_pendingInitialNavigation` only gates progress writeback.
      //
      // Reading width applies to the post column only; AppBar / PaginationBar
      // stay full-bleed in the detail pane (chrome vs. content).
      // Keep the post list mounted while consuming OpenScrollTarget so
      body: postsAsync.when(
        skipLoadingOnReload: true,
        skipLoadingOnRefresh: true,
        loading: () => _buildWidthConstrainedChild(_buildLoadingBody()),
        error: (e, st) => _buildWidthConstrainedChild(
          S1ErrorView(
            error: e,
            onRetry: () =>
                ref.read(postProvider(widget.tid).notifier).refresh(),
            onLogin: () => context.push('/login'),
          ),
        ),
        data: (state) {
          _scheduleEnsurePostKeys(state.posts.length);
          final showPrimary = isLoggedIn && state.allowReply;
          final hasNextPage = state.currentPage < state.totalPages;
          final isCompactDensity = ref.watch(
            settingsProvider
                .select((s) => s.postListDensity == ListDensity.compact),
          );
          final scheme = Theme.of(context).colorScheme;
          final visible = _visiblePosts(state);
          final hasPageQuery =
              PageSearch.normalizeQuery(_pageSearchQuery).isNotEmpty;
          final showLocateOverlay = _showLocateOverlay(state);
          if (showLocateOverlay) {
            // 兜底：任何路径下覆盖层为 true 都必须有超时强制揭示。
            _beginLocateOverlayIfNeeded();
          }
          if (!_openScrollConsumed && state.openScrollTarget != null) {
            _scheduleConsumeOpenScrollTarget();
          }

          final replyFab = showPrimary
              ? S1FabItem(
                  heroTag: 'replyDetail',
                  icon: widget.embedded
                      ? Icons.reply_outlined
                      : Icons.edit_outlined,
                  tooltip: '回复',
                  onPressed: () => _openCompose(state),
                )
              : null;

          final scrollArea = S1ContentFabOverlay(
            fab: _shareSelectMode
                ? const SizedBox.shrink()
                : ValueListenableBuilder<_ScrollFabVisibility>(
                    valueListenable: _scrollFabVisibility,
                    builder: (context, fab, _) {
                      final showScrollAdvance = fab.showScrollDown ||
                          (fab.atPageBottom && hasNextPage);
                      final advanceMode = fab.atPageBottom && hasNextPage
                          ? ScrollNavAdvanceMode.nextPage
                          : ScrollNavAdvanceMode.nextFloor;
                      return S1FabStack(
                        compact: isCompactDensity,
                        scrollNav: S1ScrollNavConfig(
                          showScrollToTop: fab.showScrollToTop,
                          showScrollAdvance: showScrollAdvance,
                          advanceMode: advanceMode,
                          onScrollToTop: _scrollToTop,
                          onScrollToNextFloor: _scrollToNextFloor,
                          onScrollToBottom: _scrollToBottom,
                          onGoToNextPage: hasNextPage
                              ? () => _goToPage(state.currentPage + 1)
                              : null,
                        ),
                        primary: replyFab,
                      );
                    },
                  ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                S1SwipePagination(
                  key: _swipeKey,
                  currentPage: state.currentPage,
                  totalPages: state.totalPages,
                  adjacentSkeletonStyle: S1SwipeAdjacentSkeletonStyle.postItem,
                  onScrollMetricsChanged: _onScrollMetricsChanged,
                  onPageChanged: _goToPage,
                  onTerminalRefresh: _shareSelectMode ? null : _refreshFromEnd,
                  pageBuilder: (context, scrollController) {
                    final list = _buildPostPageList(
                      scrollController,
                      state,
                      visible,
                      hasPageQuery,
                    );
                    return ScrollPointerGateHost(
                      onScrollEnd: _onScrollEndRecordProgress,
                      child: Scrollbar(
                        controller: scrollController,
                        // 多选模式仍保留 RefreshIndicator，只关掉下拉触发：
                        // 换掉外层 Widget 会重建 Scrollable，滚动位置归零。
                        child: RefreshIndicator(
                          notificationPredicate: (notification) =>
                              !_shareSelectMode && notification.depth == 0,
                          onRefresh: () => S1Haptics.wrapRefresh(
                            () => ref
                                .read(postProvider(widget.tid).notifier)
                                .refresh(),
                          ),
                          child: list,
                        ),
                      ),
                    );
                  },
                ),
                if (showLocateOverlay)
                  const Positioned.fill(
                    child: ThreadLocateSkeleton(),
                  ),
              ],
            ),
          );

          final pagination = _shareSelectMode
              ? _ShareSelectBottomBar(
                  selectedCount: _shareSelectedFloors.length,
                  maxCount: S1Constants.shareMaxSelectedFloors,
                  onGenerate: _shareSelectedFloors.isEmpty
                      ? null
                      : () => unawaited(_generateMultiShare(state)),
                )
              : PaginationBar(
                  currentPage: state.currentPage,
                  totalPages: state.totalPages,
                  sheetTitle: widget.embedded ? '选择楼层' : '选择页码',
                  sheetSubtitle: state.threadSubject,
                  contextLabel: widget.embedded ? '回复页' : null,
                  contextTooltip: widget.embedded ? '帖子内回复分页，非主题列表' : null,
                  useCardSurface: widget.embedded,
                  alignToReadingColumn: widget.embedded,
                  respectReadingColumnWidth: widget.embedded,
                  pageItemLabelBuilder: (page) {
                    final start = (page - 1) * state.perPage + 1;
                    final end = page * state.perPage;
                    return '第 $start - $end 楼';
                  },
                  onPageChanged: _goToPage,
                );

          final content = Column(
            children: [
              if (widget.suppressAppBar && _shareSelectMode)
                Material(
                  color: S1Surface.page(scheme),
                  elevation: 0,
                  child: SafeArea(
                    bottom: false,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Row(
                        children: [
                          IconButton(
                            tooltip: '取消',
                            onPressed: _exitShareSelectMode,
                            icon: const Icon(Icons.close),
                          ),
                          Expanded(
                            child: Text(
                              '已选 ${_shareSelectedFloors.length}/${S1Constants.shareMaxSelectedFloors}',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                          TextButton(
                            onPressed: _exitShareSelectMode,
                            child: const Text('取消'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              if (postsAsync.isLoading)
                const SizedBox(
                  height: 2,
                  child: LinearProgressIndicator(),
                ),
              if (state.isFiltering)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  color: scheme.primaryContainer,
                  child: Row(
                    children: [
                      Icon(
                        Icons.filter_alt,
                        size: 18,
                        color: scheme.onPrimaryContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '只看「${state.filterAuthorName}」的帖子',
                          style:
                              Theme.of(context).textTheme.bodyMedium?.copyWith(
                                    color: scheme.onPrimaryContainer,
                                    fontWeight: FontWeight.w500,
                                  ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () {
                          _progress.clearPageFloorMemory();
                          ref
                              .read(postProvider(widget.tid).notifier)
                              .clearFilter();
                        },
                        icon: Icon(
                          Icons.close,
                          size: 18,
                          color: scheme.onPrimaryContainer,
                        ),
                        label: Text(
                          '取消',
                          style:
                              Theme.of(context).textTheme.labelLarge?.copyWith(
                                    color: scheme.onPrimaryContainer,
                                  ),
                        ),
                      ),
                    ],
                  ),
                ),
              if (_pageSearchOpen && !_shareSelectMode)
                S1LocalSearchBar(
                  hintText: '搜索本页回复',
                  query: _pageSearchQuery,
                  onChanged: (q) => setState(() => _pageSearchQuery = q),
                  onClose: () => setState(() {
                    _pageSearchOpen = false;
                    _pageSearchQuery = '';
                  }),
                  matchCount: hasPageQuery ? visible.length : null,
                ),
              Expanded(
                child: widget.embedded
                    ? scrollArea
                    : _buildWidthConstrainedChild(scrollArea),
              ),
              pagination,
            ],
          );

          if (widget.embedded) {
            return S1ReadingColumn(showPaneGutter: true, child: content);
          }
          return content;
        },
      ),
    );

    final screen = InThreadJumpCapture(
      onCapture: _captureInThreadJump,
      child: BackButtonListener(
        onBackButtonPressed: _onSystemBack,
        child: PopScope(
          canPop: !_shareSelectMode && jumpStack.isEmpty,
          onPopInvokedWithResult: (didPop, result) {
            if (didPop) return;
            if (_shareSelectMode) {
              _exitShareSelectMode();
              return;
            }
            if (ref.read(inThreadJumpStackProvider(widget.tid)).isNotEmpty) {
              unawaited(_restoreInThreadJump());
            }
          },
          child: scaffold,
        ),
      ),
    );

    return widget.embedded
        ? screen
        : S1DesktopScaffold(highlightedTab: 0, child: screen);
  }
}

/// 行级订阅黑名单 / 登录态，避免父级 ListView 因 watch 全页重建。
class _ThreadDetailPostTile extends ConsumerWidget {
  const _ThreadDetailPostTile({
    super.key,
    required this.postKey,
    required this.post,
    required this.tid,
    required this.state,
    required this.displayFloor,
    required this.isHighlighted,
    required this.isExpandedBlocked,
    required this.shareSelectMode,
    required this.isShareSelected,
    required this.onExpandBlocked,
    required this.onFilterByAuthor,
    required this.onReply,
    required this.onShare,
    required this.onMultiShare,
    required this.onShareSelectToggle,
    required this.onEdit,
    required this.onRate,
    required this.onViewRates,
    required this.onAddToBlacklist,
    required this.onReport,
    this.highlightQuery,
  });

  final Key? postKey;
  final Post post;
  final String tid;
  final PostListState state;
  final int displayFloor;
  final bool isHighlighted;
  final bool isExpandedBlocked;
  final bool shareSelectMode;
  final bool isShareSelected;
  final VoidCallback onExpandBlocked;
  final VoidCallback onFilterByAuthor;
  final VoidCallback? onReply;
  final VoidCallback onShare;
  final VoidCallback onMultiShare;
  final VoidCallback onShareSelectToggle;
  final VoidCallback onEdit;
  final VoidCallback onRate;
  final VoidCallback onViewRates;
  final VoidCallback onAddToBlacklist;
  final VoidCallback onReport;
  final String? highlightQuery;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isPostBlocked = post.authorId.isNotEmpty &&
        ref.watch(
          blacklistHasScopeProvider(
            (
              uid: post.authorId,
              scope: BlacklistRecord.scopePost,
            ),
          ),
        );

    if (isPostBlocked && !isExpandedBlocked) {
      return RepaintBoundary(
        child: KeyedSubtree(
          key: postKey,
          child: _BlockedPostPlaceholder(
            author: post.author,
            onExpand: onExpandBlocked,
          ),
        ),
      );
    }

    final currentUid = ref.watch(
      authStateProvider.select((auth) => auth.user?.uid),
    );
    final isLoggedIn = ref.watch(
      authStateProvider.select((auth) => auth.isLoggedIn),
    );
    final canAddToBlacklist =
        post.authorId.isNotEmpty && post.authorId != currentUid;
    final canEdit = post.authorId.isNotEmpty &&
        post.authorId == currentUid &&
        !(post.isFirst && state.threadSpecial != 0);
    final canRate = isLoggedIn &&
        currentUid != null &&
        currentUid.isNotEmpty &&
        post.authorId != currentUid;

    return RepaintBoundary(
      child: PostItem(
        key: postKey,
        post: post,
        allPosts: state.posts,
        onRequestSearchAllPages: state.totalPages > 1
            ? (targetPost) => ref
                .read(postProvider(tid).notifier)
                .searchCrossPageQuotes(targetPost)
            : null,
        displayFloor: displayFloor,
        tid: tid,
        currentPage: state.currentPage,
        isHighlighted: isHighlighted,
        shareSelectMode: shareSelectMode,
        isShareSelected: isShareSelected,
        highlightQuery: highlightQuery,
        onFilterByAuthor: onFilterByAuthor,
        onReply: onReply,
        onShare: onShare,
        onMultiShare: onMultiShare,
        onShareSelectToggle: onShareSelectToggle,
        onEdit: canEdit ? onEdit : null,
        onRate: canRate ? onRate : null,
        onViewRates: onViewRates,
        onAddToBlacklist: canAddToBlacklist ? onAddToBlacklist : null,
        onReport: isLoggedIn ? onReport : null,
      ),
    );
  }
}

/// 被屏蔽楼层的可展开占位行（保留列表键位）。
class _BlockedPostPlaceholder extends ConsumerWidget {
  const _BlockedPostPlaceholder({
    required this.author,
    required this.onExpand,
  });

  final String author;
  final VoidCallback onExpand;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final name = author.isNotEmpty ? author : '未知用户';
    final tokens = PostItemDensityTokens.forDensity(
      ref.watch(settingsProvider.select((s) => s.postListDensity)),
    );
    final compactListFullBleed = ref.watch(
      settingsProvider.select((s) => s.compactListFullBleed),
    );

    return Card(
      margin: S1ReadingCardStyle.margin(
        context,
        enabled: compactListFullBleed,
        vertical: tokens.cardMarginVertical,
      ),
      elevation: 0,
      color: S1Surface.reading(scheme),
      shape: S1ReadingCardStyle.shape(
        context,
        enabled: compactListFullBleed,
      ),
      child: S1InkWell(
        onTap: onExpand,
        borderRadius: S1ReadingCardStyle.inkBorderRadius(
          context,
          enabled: compactListFullBleed,
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.cardPadding,
            vertical: tokens.cardPadding + 2,
          ),
          child: Row(
            children: [
              Icon(
                Icons.visibility_off_outlined,
                size: 20,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '已屏蔽 · $name · 点按查看',
                  style: textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 多选分享底栏：已选计数 + 生成分享图。
class _ShareSelectBottomBar extends StatelessWidget {
  const _ShareSelectBottomBar({
    required this.selectedCount,
    required this.maxCount,
    required this.onGenerate,
  });

  final int selectedCount;
  final int maxCount;
  final VoidCallback? onGenerate;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Material(
      elevation: 0,
      color: S1Surface.chrome(scheme),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '已选 $selectedCount / $maxCount',
                  style: textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurface,
                  ),
                ),
              ),
              FilledButton.icon(
                onPressed: onGenerate,
                icon: const Icon(Icons.image_outlined),
                label: const Text('生成分享图'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
