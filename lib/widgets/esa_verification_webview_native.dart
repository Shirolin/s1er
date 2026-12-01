import 'dart:async';

import 'package:cookie_jar/cookie_jar.dart' as cj;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as inapp;

import '../config/api_config.dart';
import 'esa_verification_dialog.dart';

const _windowsEsaChannel = MethodChannel('com.s1er/esa_webview');

/// Windows 端使用独立原生无 CDP WebView2 窗口承载人机验证，避免
/// `flutter_inappwebview_windows` 硬编码启用 CDP `Runtime.enable` 触发 ESA 风控。
bool get usesPlatformNativeEsaWindow =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

/// 通过 Windows 原生无 CDP WebView2 弹窗完成人机验证并返回结果。
Future<EsaNativeWindowResult> showPlatformNativeEsaVerification(
  Uri targetUri, {
  required bool darkMode,
}) async {
  try {
    final rawList = await _windowsEsaChannel.invokeMethod<List<Object?>>(
      'verify',
      <String, Object>{
        'url': targetUri.toString(),
        'darkMode': darkMode,
      },
    );
    if (rawList == null || rawList.isEmpty) {
      return const EsaNativeWindowResult();
    }
    final cookies = <cj.Cookie>[];
    for (final item in rawList) {
      if (item is! Map) continue;
      final name = item['name']?.toString() ?? '';
      final value = item['value']?.toString() ?? '';
      if (name.isEmpty || value.isEmpty) continue;
      final cookie = cj.Cookie(name, value)
        ..path = (item['path']?.toString().isNotEmpty ?? false)
            ? item['path'].toString()
            : '/'
        ..httpOnly = item['httpOnly'] == true
        ..secure = item['secure'] == true;
      final domain = item['domain']?.toString();
      if (domain != null && domain.isNotEmpty) {
        cookie.domain = domain;
      }
      final expiresMs = item['expiresMs'];
      if (expiresMs is int && expiresMs > 0) {
        cookie.expires = DateTime.fromMillisecondsSinceEpoch(
          expiresMs,
          isUtc: true,
        );
      }
      cookies.add(cookie);
    }
    return EsaNativeWindowResult(
      cookies: cookies.isEmpty ? null : cookies,
    );
  } on PlatformException catch (e) {
    debugPrint('Windows native ESA verification failed: $e');
    if (e.code == 'WEBVIEW2_UNAVAILABLE') {
      return EsaNativeWindowResult(
        unavailableReason: e.message ?? 'WebView2 运行时不可用',
      );
    }
    return const EsaNativeWindowResult();
  }
}

/// 将正在显示的 Windows 原生验证窗口置前。
Future<void> bringPlatformNativeEsaToFront() async {
  if (!usesPlatformNativeEsaWindow) return;
  try {
    await _windowsEsaChannel.invokeMethod<void>('bringToFront');
  } on PlatformException catch (e) {
    debugPrint('Windows native ESA bringToFront failed: $e');
  }
}

/// 关闭正在显示的 Windows 原生验证窗口（保留关闭前兜底 Cookie 检出）。
Future<void> cancelPlatformNativeEsaVerification() async {
  if (!usesPlatformNativeEsaWindow) return;
  try {
    await _windowsEsaChannel.invokeMethod<void>('cancel');
  } on PlatformException catch (e) {
    debugPrint('Windows native ESA cancel failed: $e');
  }
}

/// 原生端仅 Android / iOS / macOS / Windows 支持 `flutter_inappwebview`；
/// Linux 运行时降级到外部浏览器提示视图。
bool get isEsaWebViewSupported {
  if (kIsWeb) return false;
  return switch (defaultTargetPlatform) {
    TargetPlatform.android ||
    TargetPlatform.iOS ||
    TargetPlatform.macOS ||
    TargetPlatform.windows =>
      true,
    _ => false,
  };
}

Widget buildEsaVerificationWebView(
  BuildContext context, {
  required Uri targetUri,
  required String? userAgent,
  required bool Function(String name) isEsaCookieName,
  required void Function(int progress) onProgressChanged,
  required void Function(EsaWebViewLoadState state) onLoadStateChanged,
  required void Function(List<cj.Cookie> cookies) onVerified,
  required void Function(EsaWebViewActions actions) onActionsReady,
  required VoidCallback onOpenInBrowser,
}) {
  if (!isEsaWebViewSupported) {
    return EsaVerificationUnsupportedView(onOpenInBrowser: onOpenInBrowser);
  }
  return _NativeEsaVerificationWebView(
    targetUri: targetUri,
    userAgent: userAgent,
    isEsaCookieName: isEsaCookieName,
    onProgressChanged: onProgressChanged,
    onLoadStateChanged: onLoadStateChanged,
    onVerified: onVerified,
    onActionsReady: onActionsReady,
  );
}

class _NativeEsaVerificationWebView extends StatefulWidget {
  const _NativeEsaVerificationWebView({
    required this.targetUri,
    this.userAgent,
    required this.isEsaCookieName,
    required this.onProgressChanged,
    required this.onLoadStateChanged,
    required this.onVerified,
    required this.onActionsReady,
  });

  final Uri targetUri;
  final String? userAgent;
  final bool Function(String name) isEsaCookieName;
  final void Function(int progress) onProgressChanged;
  final void Function(EsaWebViewLoadState state) onLoadStateChanged;
  final void Function(List<cj.Cookie> cookies) onVerified;
  final void Function(EsaWebViewActions actions) onActionsReady;

  @override
  State<_NativeEsaVerificationWebView> createState() =>
      _NativeEsaVerificationWebViewState();
}

class _NativeEsaVerificationWebViewState
    extends State<_NativeEsaVerificationWebView> {
  static final _cookieStoreBaseUri = inapp.WebUri('${ApiConfig.baseUrl}/');
  static final _cookieStoreRootUri = inapp.WebUri('https://stage1st.com/');

  inapp.InAppWebViewController? _controller;
  bool _verified = false;
  bool _cookiesCleared = false;
  bool _challengeSeen = false;
  bool _hasMainFrameError = false;
  bool _reloadingManually = false;
  String? _initialClearanceValue;

  @override
  void initState() {
    super.initState();
    _prepareWebViewCookies();
  }

  /// 打开验证页前彻底清理 WebView Cookie Store 中残留的旧 ESA 票据，
  /// 并记录清理前旧 `acw_sc__*` 快照作为二次保险（不影响应用独立的登录 CookieJar）。
  ///
  /// 注意：Android 上 `acw_sc__v3` 是 Host-Only Cookie，传入 `domain: raw.domain`
  /// 会拼出 `Domain=stage1st.com` 导致删不掉原 Cookie；必须调用 `deleteAllCookies()`
  ///（底层走 `CookieManager.removeAllCookies`）彻底清空，并以 `domain: null` 兜底。
  Future<void> _prepareWebViewCookies() async {
    final manager = inapp.CookieManager.instance();
    final beforeCookies = await _readEsaCookies();
    _initialClearanceValue = extractEsaClearanceValue(beforeCookies);

    try {
      await manager.deleteAllCookies();
    } catch (e) {
      debugPrint('ESA CookieManager.deleteAllCookies failed: $e');
    }

    final urls = <inapp.WebUri>[
      _cookieStoreRootUri,
      _cookieStoreBaseUri,
      inapp.WebUri.uri(widget.targetUri),
    ];
    for (final url in urls) {
      try {
        final rawCookies = await manager.getCookies(url: url);
        for (final raw in rawCookies) {
          if (raw.name.isNotEmpty && widget.isEsaCookieName(raw.name)) {
            // 先按 Host-Only（domain: null）删一次，再按原 domain 删一次。
            await manager.deleteCookie(
              url: url,
              name: raw.name,
              path: raw.path ?? '/',
            );
            if (raw.domain != null && raw.domain!.isNotEmpty) {
              await manager.deleteCookie(
                url: url,
                name: raw.name,
                domain: raw.domain,
                path: raw.path ?? '/',
              );
            }
          }
        }
      } catch (e) {
        debugPrint('ESA CookieManager clear($url) failed: $e');
      }
    }
    if (mounted) {
      setState(() => _cookiesCleared = true);
    }
  }

  Future<List<cj.Cookie>> _readEsaCookies() async {
    final manager = inapp.CookieManager.instance();
    final urls = <inapp.WebUri>[
      _cookieStoreRootUri,
      _cookieStoreBaseUri,
      inapp.WebUri.uri(widget.targetUri),
    ];

    final byName = <String, cj.Cookie>{};
    for (final url in urls) {
      try {
        final rawCookies = await manager.getCookies(
          url: url,
          webViewController: _controller,
        );
        for (final raw in rawCookies) {
          final name = raw.name;
          final value = raw.value?.toString() ?? '';
          if (name.isEmpty || value.isEmpty || !widget.isEsaCookieName(name)) {
            continue;
          }
          final cookie = cj.Cookie(name, value)
            ..path = (raw.path != null && raw.path!.isNotEmpty) ? raw.path : '/'
            ..httpOnly = raw.isHttpOnly ?? true
            ..secure = raw.isSecure ?? false;
          if (raw.domain != null && raw.domain!.isNotEmpty) {
            cookie.domain = raw.domain;
          }
          final expiresMs = raw.expiresDate;
          if (expiresMs != null && expiresMs > 0) {
            cookie.expires = DateTime.fromMillisecondsSinceEpoch(
              expiresMs,
              isUtc: true,
            );
          }
          byName[name] = cookie;
        }
      } catch (e) {
        debugPrint('ESA CookieManager.getCookies($url) failed: $e');
      }
    }
    return byName.values.toList();
  }

  Future<String?> _readPageTitle() async {
    final controller = _controller;
    if (controller == null) return null;
    try {
      return await controller.getTitle();
    } catch (e) {
      debugPrint('ESA WebView getTitle failed: $e');
      return null;
    }
  }

  Future<bool> _isStillChallengePage() async {
    final controller = _controller;
    if (controller == null) return true;
    try {
      final result = await controller.evaluateJavascript(
        source: "typeof window._waf_is_mobile !== 'undefined'",
      );
      if (result == true || result == 'true' || result == 1) {
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('ESA WebView challenge check failed: $e');
      return false;
    }
  }

  Future<List<cj.Cookie>?> _checkVerificationPassed({
    bool retryOnceAfterDelay = false,
    bool requireChallengePageExited = true,
  }) async {
    if (requireChallengePageExited) {
      final stillChallenge = await _isStillChallengePage();
      if (stillChallenge) return null;
    }

    final title = requireChallengePageExited ? await _readPageTitle() : null;
    var cookies = await _readEsaCookies();
    if (hasEsaPassCookie(
      cookies,
      isEsaCookieName: widget.isEsaCookieName,
      pageTitle: title,
      previousClearanceValue: _initialClearanceValue,
      isStillChallengePage: false,
    )) {
      return cookies;
    }

    // 部分 Android 机型上 onLoadStop 触发瞬间原生 CookieManager 尚未落盘，
    // 已离开验证页时延迟 250ms 复查一次，避免滑完后停在论坛网页不自动返回。
    if (retryOnceAfterDelay && mounted && !_verified) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      if (!mounted || _verified) return null;
      if (requireChallengePageExited && await _isStillChallengePage()) {
        return null;
      }
      final retryTitle =
          requireChallengePageExited ? await _readPageTitle() : null;
      cookies = await _readEsaCookies();
      if (hasEsaPassCookie(
        cookies,
        isEsaCookieName: widget.isEsaCookieName,
        pageTitle: retryTitle,
        previousClearanceValue: _initialClearanceValue,
        isStillChallengePage: false,
      )) {
        return cookies;
      }
    }
    return null;
  }

  void _completeVerified(
    List<cj.Cookie> cookies,
    inapp.InAppWebViewController? controller,
  ) {
    if (_verified || !mounted) return;
    _verified = true;
    if (controller != null) {
      unawaited(
        controller.stopLoading().catchError((Object _) {}),
      );
    }
    widget.onVerified(cookies);
  }

  /// 滑块通过触发二次跳转时抢先检查 Cookie：一旦检测到新 `acw_sc__*` 立即
  /// `stopLoading()` 截断后续论坛网页渲染，避免闪现未登录的移动版网页并省去等待。
  Future<void> _tryPreemptiveComplete(
    inapp.InAppWebViewController controller,
  ) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      if (_verified || !mounted) return;
      if (attempt > 0) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        if (_verified || !mounted) return;
      }
      final cookies = await _readEsaCookies();
      if (_verified || !mounted) return;
      if (hasEsaPassCookie(
        cookies,
        isEsaCookieName: widget.isEsaCookieName,
        previousClearanceValue: _initialClearanceValue,
        isStillChallengePage: false,
      )) {
        _completeVerified(cookies, controller);
        return;
      }
    }
  }

  Future<void> _handleLoadStop(inapp.InAppWebViewController controller) async {
    if (_verified || !mounted || _hasMainFrameError) return;
    final stillChallenge = await _isStillChallengePage();
    if (_verified || !mounted || _hasMainFrameError) return;
    if (stillChallenge) {
      _challengeSeen = true;
      widget.onLoadStateChanged(const EsaWebViewLoadState.ready());
      return;
    }

    final passed = await _checkVerificationPassed(
      retryOnceAfterDelay: true,
      requireChallengePageExited: false,
    );
    if (_verified || !mounted) return;
    if (passed != null) {
      _completeVerified(passed, controller);
      return;
    }
    widget.onLoadStateChanged(const EsaWebViewLoadState.ready());
  }

  String _friendlyErrorMessage(inapp.WebResourceError error) {
    final type = error.type;
    if (type == inapp.WebResourceErrorType.TIMEOUT) {
      return '连接超时，请检查网络后重新加载';
    }
    if (type == inapp.WebResourceErrorType.HOST_LOOKUP ||
        type == inapp.WebResourceErrorType.CANNOT_CONNECT_TO_HOST ||
        type == inapp.WebResourceErrorType.NOT_CONNECTED_TO_INTERNET) {
      return '无法连接到 Stage1st，请检查网络或代理设置';
    }
    if (type == inapp.WebResourceErrorType.SECURE_CONNECTION_FAILED ||
        type == inapp.WebResourceErrorType.SERVER_CERTIFICATE_UNTRUSTED) {
      return '安全连接校验失败，请检查系统时间或网络环境';
    }
    return error.description.trim().isNotEmpty
        ? '加载出错：${error.description.trim()}'
        : '网络连接异常，请稍后重试';
  }

  @override
  Widget build(BuildContext context) {
    if (!_cookiesCleared) {
      // 外壳 EsaVerificationDialog 已显示统一主题色加载占位层，此处保持静默避免双转圈。
      return const SizedBox.shrink();
    }
    return inapp.InAppWebView(
      initialUrlRequest: inapp.URLRequest(
        url: inapp.WebUri.uri(widget.targetUri),
      ),
      initialSettings: inapp.InAppWebViewSettings(
        // 留空以使用各平台 WebView 真实原生 UA，避免桌面 WebView2 / Android WebView
        // 伪装为 iPhone Safari 触发阿里云 ESA 环境指纹风控。
        userAgent: widget.userAgent ?? '',
        javaScriptEnabled: true,
        domStorageEnabled: true,
        useShouldOverrideUrlLoading: true,
        mediaPlaybackRequiresUserGesture: true,
        allowsBackForwardNavigationGestures: false,
      ),
      onWebViewCreated: (controller) {
        _controller = controller;
        widget.onActionsReady(
          EsaWebViewActions(
            reload: () async {
              _hasMainFrameError = false;
              _challengeSeen = false;
              _reloadingManually = true;
              widget.onLoadStateChanged(const EsaWebViewLoadState.loading());
              try {
                await controller.loadUrl(
                  urlRequest: inapp.URLRequest(
                    url: inapp.WebUri.uri(widget.targetUri),
                  ),
                );
              } catch (e) {
                debugPrint('ESA WebView reload failed: $e');
              }
            },
            checkCookies: () => _checkVerificationPassed(
              requireChallengePageExited: false,
            ),
          ),
        );
      },
      onProgressChanged: (_, progress) {
        widget.onProgressChanged(progress);
      },
      shouldOverrideUrlLoading: (_, navigationAction) async {
        // 仅校验主文档导航，避免误拦截阿里云滑块内部的 iframe / 子资源请求。
        if (navigationAction.isForMainFrame == false) {
          return inapp.NavigationActionPolicy.ALLOW;
        }
        final webUri = navigationAction.request.url;
        if (webUri == null) return inapp.NavigationActionPolicy.ALLOW;
        final parsed = Uri.tryParse(webUri.rawValue);
        if (parsed != null && isAllowedEsaVerificationUri(parsed)) {
          return inapp.NavigationActionPolicy.ALLOW;
        }
        return inapp.NavigationActionPolicy.CANCEL;
      },
      onLoadStart: (controller, _) {
        if (_verified || !mounted) return;
        _hasMainFrameError = false;
        if (_challengeSeen && !_reloadingManually) {
          widget.onLoadStateChanged(const EsaWebViewLoadState.verifying());
          unawaited(_tryPreemptiveComplete(controller));
          return;
        }
        _reloadingManually = false;
        widget.onLoadStateChanged(const EsaWebViewLoadState.loading());
      },
      onLoadStop: (controller, _) async {
        await _handleLoadStop(controller);
      },
      onReceivedError: (_, request, error) {
        if (_verified || !mounted) return;
        if (request.isForMainFrame == false) return;
        if (error.type == inapp.WebResourceErrorType.CANCELLED) return;
        _hasMainFrameError = true;
        widget.onLoadStateChanged(
          EsaWebViewLoadState.error(_friendlyErrorMessage(error)),
        );
      },
    );
  }
}
