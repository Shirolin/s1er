import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/notice_item.dart';
import '../services/api_service.dart';
import 'api_service_provider.dart';
import 'async_request_guard.dart';
import 'unread_count_provider.dart';

class NoticeListState {
  NoticeListState({
    this.items = const [],
    this.currentPage = 1,
    this.totalPages = 1,
    this.feed = NoticeFeed.mypost,
  });

  final List<NoticeItem> items;
  final int currentPage;
  final int totalPages;
  final NoticeFeed feed;

  NoticeListState copyWith({
    List<NoticeItem>? items,
    int? currentPage,
    int? totalPages,
    NoticeFeed? feed,
  }) {
    return NoticeListState(
      items: items ?? this.items,
      currentPage: currentPage ?? this.currentPage,
      totalPages: totalPages ?? this.totalPages,
      feed: feed ?? this.feed,
    );
  }
}

class NoticeListNotifier extends AsyncNotifier<NoticeListState>
    with AsyncRequestGuard {
  NoticeListNotifier({this.seed});

  final NoticeListState? seed;
  final Map<NoticeFeed, NoticeListState> _cache = {};

  @override
  Future<NoticeListState> build() async {
    final token = nextRequestToken();
    if (seed != null) {
      _cache[seed!.feed] = seed!;
      final seeded = seed!;
      // Yield so merge is not a sync side-effect during provider build.
      await Future<void>.value();
      if (!isRequestActive(token)) return seeded;
      if (seeded.feed == NoticeFeed.mypost) {
        ref
            .read(unreadCountProvider.notifier)
            .mergeMypostFromList(seeded.items);
      }
      return seeded;
    }
    final loaded = await _loadPage(NoticeFeed.mypost, 1, token: token);
    if (!isRequestActive(token) && ref.mounted) {
      return state.asData?.value ?? loaded;
    }
    return loaded;
  }

  ApiService get _apiService => ref.read(apiServiceProvider);

  Future<NoticeListState> _loadPage(
    NoticeFeed feed,
    int page, {
    required int token,
  }) async {
    final result = await _apiService.getNoticeList(feed: feed, page: page);
    final next = NoticeListState(
      items: result.items,
      currentPage: result.currentPage,
      totalPages: result.totalPages,
      feed: feed,
    );
    if (!isRequestActive(token)) return next;
    if (feed == NoticeFeed.mypost) {
      ref.read(unreadCountProvider.notifier).mergeMypostFromList(result.items);
    }
    _cache[feed] = next;
    return next;
  }

  Future<void> selectFeed(NoticeFeed feed) async {
    if (state.asData?.value.feed == feed) return;
    final token = nextRequestToken();
    final cached = _cache[feed];
    if (cached != null) {
      state = AsyncValue.data(cached);
      return;
    }
    state = const AsyncValue.loading();
    final next = await AsyncValue.guard(
      () => _loadPage(feed, 1, token: token),
    );
    if (!isRequestActive(token)) return;
    state = next;
  }

  Future<void> goToPage(int page) async {
    final token = nextRequestToken();
    final current = state.asData?.value;
    final feed = current?.feed ?? NoticeFeed.mypost;
    final next = await AsyncValue.guard(
      () => _loadPage(feed, page, token: token),
    );
    if (!isRequestActive(token)) return;
    if (next.hasError && current != null) {
      state = AsyncValue.data(current);
      return;
    }
    state = next;
  }

  Future<void> refresh() async {
    final token = nextRequestToken();
    final currentPage = state.asData?.value.currentPage ?? 1;
    final feed = state.asData?.value.feed ?? NoticeFeed.mypost;
    state = const AsyncValue.loading();
    final next = await AsyncValue.guard(
      () => _loadPage(feed, currentPage, token: token),
    );
    if (!isRequestActive(token)) return;
    state = next;
  }
}

final noticeListProvider =
    AsyncNotifierProvider.autoDispose<NoticeListNotifier, NoticeListState>(
  NoticeListNotifier.new,
);
