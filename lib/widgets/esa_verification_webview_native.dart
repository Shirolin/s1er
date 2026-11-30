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

/// 通过 Windows 原生无 CDP WebView2 弹窗完成人机验证并返回 ESA Cookie 列表。
Future<List<cj.Cookie>?> showPlatformNativeEsaVerification(
  Uri targetUri,
) async {
  try {
    final rawList = await _windowsEsaChannel.invokeMethod<List<Object?>>(
      'verify',
      <String, Object>{'url': targetUri.toString()},
    );
    if (rawList == null || rawList.isEmpty) return null;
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
    return cookies.isEmpty ? null : cookies;
  } on PlatformException catch (e) {
    debugPrint('Windows native ESA verification failed: $e');
    return null;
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
    required this.onVerified,
    required this.onActionsReady,
  });

  final Uri targetUri;
  final String? userAgent;
  final bool Function(String name) isEsaCookieName;
  final void Function(int progress) onProgressChanged;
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

  Future<void> _tryAutoComplete() async {
    if (_verified || !mounted) return;
    final passed = await _checkVerificationPassed(retryOnceAfterDelay: true);
    if (passed != null && !_verified && mounted) {
      _verified = true;
      widget.onVerified(passed);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_cookiesCleared) {
      return const Center(child: CircularProgressIndicator());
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
              try {
                await controller.reload();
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
      onLoadStop: (_, __) async {
        await _tryAutoComplete();
      },
    );
  }
}
