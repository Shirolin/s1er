import 'dart:async';
import 'package:cookie_jar/cookie_jar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/app_prompt_coordinator.dart';
import '../utils/esa_challenge.dart';
import 'http_client.dart';
import 'talker.dart';

typedef EsaVerificationHandler = Future<List<Cookie>?> Function(Uri targetUri);
typedef EsaPromptGate = Future<List<Cookie>?> Function({
  required bool userInitiated,
  required Future<List<Cookie>?> Function() action,
});

/// 阿里云 ESA 人机验证全局单飞协调器。
///
/// 并发请求同时撞上 ESA 拦截时，仅弹出一次用户可见验证页；
/// 验证通过后合并通行 Cookie，用户取消后进入冷却期避免后台请求反复弹窗。
class EsaVerificationCoordinator {
  EsaVerificationCoordinator({
    required Future<void> Function(List<Cookie> cookies) onCookiesObtained,
    EsaPromptGate? promptGate,
    Duration cooldown = const Duration(seconds: 30),
    Duration autoRetriggerGuard = const Duration(seconds: 10),
    DateTime Function()? now,
  })  : _onCookiesObtained = onCookiesObtained,
        _promptGate = promptGate,
        _cooldown = cooldown,
        _autoRetriggerGuard = autoRetriggerGuard,
        _now = now ?? DateTime.now;

  final Future<void> Function(List<Cookie> cookies) _onCookiesObtained;
  final EsaPromptGate? _promptGate;
  final Duration _cooldown;
  final Duration _autoRetriggerGuard;
  final DateTime Function() _now;

  EsaVerificationHandler? _handler;
  Future<bool>? _inFlight;
  DateTime? _lastCancelledAt;
  DateTime? _lastCompletedAt;

  void registerHandler(EsaVerificationHandler handler) {
    _handler = handler;
  }

  void unregisterHandler(EsaVerificationHandler handler) {
    if (identical(_handler, handler) || _handler == handler) {
      _handler = null;
    }
  }

  bool get hasHandler => _handler != null;

  bool get isInCooldown {
    final cancelledAt = _lastCancelledAt;
    if (cancelledAt == null) return false;
    final elapsed = _now().difference(cancelledAt);
    return elapsed >= Duration.zero && elapsed < _cooldown;
  }

  /// 请求执行一次人机验证（全局单飞）。
  ///
  /// - 并发调用复用同一个进行中的 [Future]；
  /// - 无 handler 或非 [userInitiated] 且处于取消冷却期时直接返回 `false`；
  /// - handler 返回包含至少一个有效 ESA Cookie 的列表时，回调 [onCookiesObtained] 并返回 `true`；
  /// - handler 返回 `null`、空列表或无有效 ESA Cookie 时记录冷却时间并返回 `false`。
  Future<bool> requestVerification({
    required Uri targetUri,
    bool userInitiated = false,
  }) {
    final existing = _inFlight;
    if (existing != null) {
      return existing;
    }

    final handler = _handler;
    if (handler == null) {
      return Future<bool>.value(false);
    }

    if (!userInitiated && isInCooldown) {
      return Future<bool>.value(false);
    }

    // 熔断保护：若刚在短时间内自动完成过验证，紧接着又撞上拦截，说明票据未生效，
    // 直接进入冷却并交由错误页「前往验证」按钮手动触发，避免反复闪烁弹窗。
    final completedAt = _lastCompletedAt;
    if (!userInitiated && completedAt != null) {
      final elapsed = _now().difference(completedAt);
      if (elapsed >= Duration.zero && elapsed < _autoRetriggerGuard) {
        _lastCancelledAt = _now();
        return Future<bool>.value(false);
      }
    }

    final completer = Completer<bool>();
    _inFlight = completer.future;

    _runVerification(
      handler,
      targetUri,
      userInitiated: userInitiated,
    ).then(
      completer.complete,
      onError: (Object error, StackTrace stackTrace) {
        talker.handle(error, stackTrace, 'ESA verification unexpected error');
        completer.complete(false);
      },
    ).whenComplete(() {
      if (identical(_inFlight, completer.future)) {
        _inFlight = null;
      }
    });

    return completer.future;
  }

  Future<bool> _runVerification(
    EsaVerificationHandler handler,
    Uri targetUri, {
    required bool userInitiated,
  }) async {
    try {
      final gate = _promptGate;
      final rawCookies = gate != null
          ? await gate(
              userInitiated: userInitiated,
              action: () => handler(targetUri),
            )
          : await handler(targetUri);
      if (rawCookies == null || rawCookies.isEmpty) {
        _lastCancelledAt = _now();
        return false;
      }

      final esaCookies = EsaChallengeDetector.filterEsaCookies(rawCookies);
      if (esaCookies.isEmpty) {
        _lastCancelledAt = _now();
        return false;
      }

      await _onCookiesObtained(esaCookies);
      _lastCancelledAt = null;
      _lastCompletedAt = _now();
      return true;
    } catch (error, stackTrace) {
      talker.handle(error, stackTrace, 'ESA verification handler failed');
      _lastCancelledAt = _now();
      return false;
    }
  }
}

final esaVerificationCoordinatorProvider =
    Provider<EsaVerificationCoordinator>((ref) {
  return EsaVerificationCoordinator(
    onCookiesObtained: (cookies) =>
        ref.read(httpClientProvider).mergeEsaCookies(cookies),
    promptGate: ({
      required bool userInitiated,
      required Future<List<Cookie>?> Function() action,
    }) {
      return ref.read(appPromptCoordinatorProvider).runExclusive(
            priority: userInitiated
                ? AppPromptPriority.userInitiatedVerification
                : AppPromptPriority.autoVerification,
            action: action,
          );
    },
  );
});
