import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/favorite_item.dart';
import '../providers/auth_provider.dart';
import '../services/api_service.dart';
import 'api_service_provider.dart';
import 'async_request_guard.dart';

enum FavoriteSegment { all, thread, forum }

extension FavoriteSegmentX on FavoriteSegment {
  String? get apiType {
    switch (this) {
      case FavoriteSegment.all:
        return null;
      case FavoriteSegment.thread:
        return 'thread';
      case FavoriteSegment.forum:
        return 'forum';
    }
  }
}

class FavoriteListState {
  FavoriteListState({
    this.items = const [],
    this.currentPage = 1,
    this.totalPages = 1,
  });

  final List<FavoriteItem> items;
  final int currentPage;
  final int totalPages;

  FavoriteListState copyWith({
    List<FavoriteItem>? items,
    int? currentPage,
    int? totalPages,
  }) {
    return FavoriteListState(
      items: items ?? this.items,
      currentPage: currentPage ?? this.currentPage,
      totalPages: totalPages ?? this.totalPages,
    );
  }
}

class FavoriteListNotifier extends AsyncNotifier<FavoriteListState>
    with AsyncRequestGuard {
  FavoriteListNotifier(this.segment);

  final FavoriteSegment segment;

  @override
  Future<FavoriteListState> build() async {
    final token = nextRequestToken();
    final loaded = await _loadPage(1);
    if (!isRequestActive(token) && ref.mounted) {
      return state.asData?.value ?? loaded;
    }
    return loaded;
  }

  ApiService get _apiService => ref.read(apiServiceProvider);

  String? get _uid {
    final user = ref.read(authStateProvider).user;
    return user?.uid;
  }

  Future<FavoriteListState> _loadPage(int page) async {
    final uid = _uid;
    if (uid == null || uid.isEmpty) {
      throw LoginRequiredException();
    }

    final result = await _apiService.getFavoriteList(
      uid: uid,
      type: segment.apiType,
      page: page,
    );
    return FavoriteListState(
      items: result.items,
      currentPage: result.currentPage,
      totalPages: result.totalPages,
    );
  }

  Future<void> goToPage(int page) async {
    final token = nextRequestToken();
    final current = state.asData?.value;
    final next = await AsyncValue.guard(() => _loadPage(page));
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
    state = const AsyncValue.loading();
    final next = await AsyncValue.guard(() => _loadPage(currentPage));
    if (!isRequestActive(token)) return;
    state = next;
  }

  Future<bool> removeItem(FavoriteItem item) async {
    if (item.favid.isEmpty) return false;

    final current = state.asData?.value;
    if (current == null) return false;

    final token = currentRequestToken;
    final optimistic =
        current.items.where((e) => e.favid != item.favid).toList();
    state = AsyncValue.data(current.copyWith(items: optimistic));

    final result = await _apiService.removeFavorite(favid: item.favid);
    if (!result.isSuccess) {
      if (isRequestActive(token)) {
        state = AsyncValue.data(current);
      }
      return false;
    }
    return true;
  }
}

final favoriteListProvider = AsyncNotifierProvider.autoDispose
    .family<FavoriteListNotifier, FavoriteListState, FavoriteSegment>(
  FavoriteListNotifier.new,
);
