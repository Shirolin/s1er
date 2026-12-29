import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/blacklist_record.dart';
import '../models/private_message.dart';
import '../models/pm_send_result.dart';
import '../services/api_service.dart';
import 'api_service_provider.dart';
import 'async_request_guard.dart';
import 'auth_provider.dart';
import 'blacklist_provider.dart';

class PmConversationState {
  const PmConversationState({
    this.items = const [],
    this.currentPage = 1,
    this.totalPages = 1,
    this.isBlocked = false,
    this.isSending = false,
    this.sendStatusUnknown = false,
    this.sendError,
  });

  final List<PrivateMessage> items;
  final int currentPage;
  final int totalPages;
  final bool isBlocked;
  final bool isSending;
  final bool sendStatusUnknown;
  final String? sendError;

  PmConversationState copyWith({
    List<PrivateMessage>? items,
    int? currentPage,
    int? totalPages,
    bool? isBlocked,
    bool? isSending,
    bool? sendStatusUnknown,
    String? sendError,
    bool clearSendError = false,
  }) {
    return PmConversationState(
      items: items ?? this.items,
      currentPage: currentPage ?? this.currentPage,
      totalPages: totalPages ?? this.totalPages,
      isBlocked: isBlocked ?? this.isBlocked,
      isSending: isSending ?? this.isSending,
      sendStatusUnknown: sendStatusUnknown ?? this.sendStatusUnknown,
      sendError: clearSendError ? null : (sendError ?? this.sendError),
    );
  }
}

class PmConversationNotifier extends AsyncNotifier<PmConversationState>
    with AsyncRequestGuard {
  PmConversationNotifier(this.touid);

  final String touid;

  @override
  Future<PmConversationState> build() async {
    final blocked = ref.watch(
      blacklistHasScopeProvider(
        (uid: touid, scope: BlacklistRecord.scopePm),
      ),
    );
    final token = nextRequestToken();
    if (blocked) {
      return const PmConversationState(isBlocked: true);
    }
    final loaded = await _loadPage(1);
    if (!isRequestActive(token) && ref.mounted) {
      return state.asData?.value ?? loaded;
    }
    return loaded;
  }

  ApiService get _apiService => ref.read(apiServiceProvider);

  Future<PmConversationState> _loadPage(int page) async {
    final result = await _apiService.getPmConversation(touid, page: page);
    return PmConversationState(
      items: result.items,
      currentPage: result.currentPage,
      totalPages: result.totalPages,
    );
  }

  Future<void> goToPage(int page) async {
    final token = nextRequestToken();
    final previous = state.asData?.value;
    final next = await AsyncValue.guard(() => _loadPage(page));
    if (!isRequestActive(token)) return;
    if (next.hasError && previous != null) {
      state = AsyncValue.data(previous);
      return;
    }
    state = next;
  }

  Future<void> refresh() async {
    final token = nextRequestToken();
    final page = state.asData?.value.currentPage ?? 1;
    state = const AsyncValue.loading();
    final next = await AsyncValue.guard(() => _loadPage(page));
    if (!isRequestActive(token)) return;
    state = next;
  }

  Future<PmSendResult> sendMessage(String message) async {
    final selfUid = ref.read(authStateProvider).user?.uid;
    if (selfUid != null && selfUid.isNotEmpty && selfUid == touid) {
      return const PmSendResult.rejected('不能给自己发送私信');
    }
    final current = state.asData?.value;
    if (current?.isBlocked == true) {
      return const PmSendResult.rejected('该用户已在私信范围中被屏蔽');
    }
    if (current?.sendStatusUnknown == true) {
      return const PmSendResult.uncertain('请先刷新会话确认上一条私信状态');
    }
    if (current != null) {
      state = AsyncValue.data(
        current.copyWith(
          isSending: true,
          clearSendError: true,
        ),
      );
    }
    final result = await _apiService.sendPrivateMessage(
      touid: touid,
      message: message,
    );
    if (!ref.mounted) return result;
    final latest = state.asData?.value ?? current;
    if (latest != null) {
      state = AsyncValue.data(
        latest.copyWith(
          isSending: false,
          sendStatusUnknown: result.isUncertain,
          sendError: result.message,
        ),
      );
    }
    if (result.isSuccess) {
      // 发送已经成功；会话刷新失败或被后续请求覆盖不回滚发送结果。
      final reloadToken = nextRequestToken();
      final reloaded = await AsyncValue.guard(() => _loadPage(1));
      if (!reloaded.hasError && isRequestActive(reloadToken)) {
        state = reloaded;
      }
    }
    return result;
  }
}

final pmConversationProvider = AsyncNotifierProvider.autoDispose
    .family<PmConversationNotifier, PmConversationState, String>(
  PmConversationNotifier.new,
);
