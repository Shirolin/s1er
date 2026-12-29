import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/blacklist_record.dart';
import '../models/thread.dart';
import '../models/thread_list_query.dart';
import 'api_service_provider.dart';
import 'async_request_guard.dart';
import 'blacklist_provider.dart';
import 'pinned_threads_provider.dart';
import 'settings_provider.dart';
import '../services/api_service.dart';
import '../services/discuz_parser.dart';

class ThreadListState {
  ThreadListState({
    this.threads = const [],
    this.sourceThreads = const [],
    this.currentPage = 1,
    this.totalPages = 1,
    this.forumName,
    this.userReadAccess,
    this.threadTypes = const {},
    this.selectedTypeId,
    this.query = ThreadListQuery.defaults,
    this.isLoading = false,
    this.errorMessage,
  });

  final List<Thread> threads;
  final List<Thread> sourceThreads;
  final int currentPage;
  final int totalPages;
  final String? forumName;
  final int? userReadAccess;
  final Map<String, String> threadTypes;
  final String? selectedTypeId;
  final ThreadListQuery query;
  final bool isLoading;
  final String? errorMessage;

  ThreadListState copyWith({
    List<Thread>? threads,
    List<Thread>? sourceThreads,
    int? currentPage,
    int? totalPages,
    String? forumName,
    int? userReadAccess,
    Map<String, String>? threadTypes,
    String? selectedTypeId,
    bool clearSelectedType = false,
    ThreadListQuery? query,
    bool? isLoading,
    String? errorMessage,
    bool clearError = false,
  }) {
    return ThreadListState(
      threads: threads ?? this.threads,
      sourceThreads: sourceThreads ?? this.sourceThreads,
      currentPage: currentPage ?? this.currentPage,
      totalPages: totalPages ?? this.totalPages,
      forumName: forumName ?? this.forumName,
      userReadAccess: userReadAccess ?? this.userReadAccess,
      threadTypes: threadTypes ?? this.threadTypes,
      selectedTypeId:
          clearSelectedType ? null : (selectedTypeId ?? this.selectedTypeId),
      query: query ?? this.query,
      isLoading: isLoading ?? this.isLoading,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class ThreadListNotifier extends AsyncNotifier<ThreadListState>
    with AsyncRequestGuard {
  ThreadListNotifier(this.fid);

  final String fid;
  String? _selectedTypeId;
  ThreadListQuery _query = ThreadListQuery.defaults;
  Map<String, String> _threadTypes = const {};

  @override
  Future<ThreadListState> build() async {
    ref.listen(blacklistProvider, (_, __) => _refilterCurrentPage());
    ref.listen(
      settingsProvider.select((s) => s.hideStickyEffectiveFor(fid)),
      (_, __) => _refilterCurrentPage(),
    );
    final token = nextRequestToken();
    final loaded = await _loadPage(
      1,
      token: token,
      typeId: _selectedTypeId,
      query: _query,
    );
    if (loaded != null) return loaded;
    if (ref.mounted) {
      return state.asData?.value ?? ThreadListState();
    }
    return ThreadListState();
  }

  ApiService get _apiService => ref.read(apiServiceProvider);

  Future<ThreadListState?> _loadPage(
    int page, {
    required int token,
    required String? typeId,
    required ThreadListQuery query,
  }) async {
    final result = await _apiService.getThreadListRaw(
      fid,
      page: page,
      typeId: typeId,
      query: query,
    );
    if (!isRequestActive(token)) return null;
    final threads = DiscuzParser.parseThreadList(result);
    final parsedTypes = DiscuzParser.parseThreadTypes(result);
    if (parsedTypes.isNotEmpty) _threadTypes = parsedTypes;
    final filtered = _filterThreads(threads);
    final totalPages = DiscuzParser.parseThreadListTotalPages(
      result,
      currentPage: page,
      itemCount: threads.length,
      isFiltered: typeId != null || !query.isDefault,
    );
    _mergePinnedReplyCounts(threads);
    return ThreadListState(
      threads: filtered,
      sourceThreads: threads,
      currentPage: page,
      totalPages: totalPages,
      forumName: DiscuzParser.parseForumDisplayName(result),
      userReadAccess: DiscuzParser.parseReadAccess(result),
      threadTypes: _threadTypes,
      selectedTypeId: typeId,
      query: query,
    );
  }

  void _mergePinnedReplyCounts(List<Thread> threads) {
    if (!ref.mounted || threads.isEmpty) return;
    final pinned = ref.read(pinnedThreadsProvider);
    if (pinned.isEmpty) return;
    final pinnedTids = {for (final p in pinned) p.tid};
    final updates = <String, int>{};
    for (final thread in threads) {
      if (!pinnedTids.contains(thread.tid)) continue;
      updates[thread.tid] = thread.replies;
    }
    if (updates.isEmpty) return;
    ref.read(pinnedThreadsProvider.notifier).mergeReplyCounts(updates);
  }

  List<Thread> _filterThreads(List<Thread> threads) {
    final hideSticky = ref.read(settingsProvider).hideStickyEffectiveFor(fid);
    return threads.where((t) {
      if (hideSticky && t.isSticky) return false;
      return t.authorId.isEmpty ||
          !ref
              .read(blacklistServiceProvider)
              .hasScope(t.authorId, BlacklistRecord.scopeThread);
    }).toList();
  }

  void _refilterCurrentPage() {
    if (!ref.mounted) return;
    final current = state.asData?.value;
    if (current == null) return;
    state = AsyncValue.data(
      current.copyWith(threads: _filterThreads(current.sourceThreads)),
    );
  }

  Future<void> goToPage(int page) async {
    final token = nextRequestToken();
    final current = state.asData?.value;
    if (current != null) {
      state = AsyncValue.data(
        current.copyWith(isLoading: true, clearError: true),
      );
    }
    try {
      final loaded = await _loadPage(
        page,
        token: token,
        typeId: _selectedTypeId,
        query: _query,
      );
      if (loaded == null || !isRequestActive(token)) return;
      state = AsyncValue.data(loaded);
    } catch (error) {
      if (!isRequestActive(token)) return;
      if (current != null) {
        state = AsyncValue.data(
          current.copyWith(isLoading: false, errorMessage: error.toString()),
        );
      } else {
        rethrow;
      }
    }
  }

  Future<void> selectType(String? typeId) async {
    final normalized = typeId == null || typeId.isEmpty ? null : typeId;
    if (_selectedTypeId == normalized) return;
    final token = nextRequestToken();
    final previousType = _selectedTypeId;
    final current = state.asData?.value;
    _selectedTypeId = normalized;
    if (current != null) {
      state = AsyncValue.data(
        current.copyWith(
          selectedTypeId: normalized,
          clearSelectedType: normalized == null,
          isLoading: true,
          clearError: true,
        ),
      );
    }
    try {
      final loaded = await _loadPage(
        1,
        token: token,
        typeId: normalized,
        query: _query,
      );
      if (loaded == null || !isRequestActive(token)) return;
      state = AsyncValue.data(loaded);
    } catch (error) {
      if (!isRequestActive(token)) return;
      _selectedTypeId = previousType;
      if (current != null) {
        state = AsyncValue.data(
          current.copyWith(isLoading: false, errorMessage: error.toString()),
        );
      } else {
        rethrow;
      }
    }
  }

  Future<void> setQuery(ThreadListQuery query) async {
    if (_query == query) return;
    final token = nextRequestToken();
    final previousQuery = _query;
    final current = state.asData?.value;
    _query = query;
    if (current != null) {
      state = AsyncValue.data(
        current.copyWith(
          query: query,
          isLoading: true,
          clearError: true,
        ),
      );
    }
    try {
      final loaded = await _loadPage(
        1,
        token: token,
        typeId: _selectedTypeId,
        query: query,
      );
      if (loaded == null || !isRequestActive(token)) return;
      state = AsyncValue.data(loaded);
    } catch (error) {
      if (!isRequestActive(token)) return;
      _query = previousQuery;
      if (current != null) {
        state = AsyncValue.data(
          current.copyWith(isLoading: false, errorMessage: error.toString()),
        );
      } else {
        rethrow;
      }
    }
  }

  Future<void> refresh() async {
    final token = nextRequestToken();
    final current = state.asData?.value;
    final page = current?.currentPage ?? 1;
    if (current != null) {
      state = AsyncValue.data(
        current.copyWith(isLoading: true, clearError: true),
      );
    } else {
      state = const AsyncValue.loading();
    }
    try {
      final loaded = await _loadPage(
        page,
        token: token,
        typeId: _selectedTypeId,
        query: _query,
      );
      if (loaded == null || !isRequestActive(token)) return;
      state = AsyncValue.data(loaded);
    } catch (error, stackTrace) {
      if (!isRequestActive(token)) return;
      if (current != null) {
        state = AsyncValue.data(
          current.copyWith(isLoading: false, errorMessage: error.toString()),
        );
      } else {
        state = AsyncValue.error(error, stackTrace);
      }
    }
  }
}

final threadListProvider = AsyncNotifierProvider.autoDispose
    .family<ThreadListNotifier, ThreadListState, String>(
  ThreadListNotifier.new,
);
