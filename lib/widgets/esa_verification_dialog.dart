import 'package:cookie_jar/cookie_jar.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../theme/app_theme.dart';
import '../utils/s1_snack_bar.dart';
import 'esa_verification_webview_native.dart'
    if (dart.library.js_interop) 'esa_verification_webview_stub.dart'
    as esa_webview;
import 's1_system_bottom_inset.dart';

/// 外部浏览器启动器（默认 [launchUrl]，测试可注入桩）。
typedef EsaBrowserLauncher = Future<bool> Function(
  Uri uri, {
  LaunchMode mode,
});

/// 平台 WebView 向外暴露的操作句柄（刷新与手动读取原生 Cookie）。
class EsaWebViewActions {
  const EsaWebViewActions({
    required this.reload,
    required this.checkCookies,
  });

  final Future<void> Function() reload;
  final Future<List<Cookie>?> Function() checkCookies;
}

/// 可注入的 WebView 构建器，便于组件测试隔离原生 WebView 通道。
typedef EsaWebViewBuilder = Widget Function(
  BuildContext context, {
  required Uri targetUri,
  required String? userAgent,
  required bool Function(String name) isEsaCookieName,
  required void Function(int progress) onProgressChanged,
  required void Function(List<Cookie> cookies) onVerified,
  required void Function(EsaWebViewActions actions) onActionsReady,
  required VoidCallback onOpenInBrowser,
});

/// 阿里云 ESA 验证页允许主文档导航的域名白名单。
const List<String> _allowedEsaHosts = [
  'stage1st.com',
  'saraba1st.com',
  'alicdn.com',
  'aliyun.com',
  'aliyuncs.com',
  'alibaba.com',
  'mmstat.com',
  'tbcdn.cn',
  'geetest.com',
];

/// 判断 [uri] 是否在 ESA 人机验证允许的域名白名单内。
///
/// 仅允许 `http` / `https` 协议，且 host 精确匹配白名单域或其合法子域，
/// 拒绝无关外站主文档导航与非 HTTP 协议。
bool isAllowedEsaVerificationUri(Uri uri) {
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'https' && scheme != 'http') return false;
  final host = uri.host.toLowerCase();
  if (host.isEmpty) return false;
  for (final allowed in _allowedEsaHosts) {
    if (host == allowed || host.endsWith('.$allowed')) {
      return true;
    }
  }
  return false;
}

/// 从 Cookie 列表中提取阿里云 ESA 通行票据（`acw_sc__*`）的值；不存在返回 `null`。
String? extractEsaClearanceValue(Iterable<Cookie> cookies) {
  for (final cookie in cookies) {
    if (cookie.value.isNotEmpty &&
        cookie.name.toLowerCase().startsWith('acw_sc__')) {
      return cookie.value;
    }
  }
  return null;
}

/// 判断当前读取到的 ESA Cookie 是否已满足「验证通过」条件。
///
/// 实测阿里云 ESA 拦截页本身就会下发 `acw_tc` 与 `cdn_sec_tc`，且 Android
/// WebView 在 `<title>` 为空时 `getTitle()` 会返回 URL 而非空串，因此绝不能
/// 仅凭 `acw_tc` / `cdn_sec_tc` + 标题判定通过：
/// 1. 当前页面不能仍停留在 ESA 拦截页（[isStillChallengePage] 必须为 `false`）；
/// 2. 必须检测到滑块通过后才颁发的通行票据（`acw_sc__v3` 等 `acw_sc__*`）；
/// 3. 若打开验证页前已有旧票据 [previousClearanceValue]，新票据必须与其不同，
///    防止切网/IP 变更后因旧 Host-Only Cookie 未清干净而秒退。
bool hasEsaPassCookie(
  List<Cookie> cookies, {
  required bool Function(String name) isEsaCookieName,
  String? pageTitle,
  String? previousClearanceValue,
  bool isStillChallengePage = false,
}) {
  if (isStillChallengePage) return false;

  final normalizedTitle = pageTitle?.trim().toLowerCase() ?? '';
  if (normalizedTitle.contains('verification') ||
      normalizedTitle.contains('just a moment')) {
    return false;
  }

  final esaCookies = cookies
      .where((c) => c.value.isNotEmpty && isEsaCookieName(c.name))
      .toList();
  if (esaCookies.isEmpty) return false;

  final clearanceValue = extractEsaClearanceValue(esaCookies);
  if (clearanceValue == null) return false;
  if (previousClearanceValue != null &&
      previousClearanceValue.isNotEmpty &&
      clearanceValue == previousClearanceValue) {
    return false;
  }
  return true;
}

/// 打开跨平台 ESA 人机安全验证全屏模态页。
///
/// - Android / iOS / macOS / Windows：展示 `InAppWebView` 由用户亲手完成滑块，
///   验证通过后自动读取原生 Cookie Store（含 HttpOnly）并返回 ESA Cookie 列表；
/// - Web / Linux：展示友好降级提示，提供「在浏览器打开论坛」按钮；
/// - 用户手动关闭返回 `null`。
Future<List<Cookie>?> showEsaVerificationDialog(
  BuildContext context, {
  required Uri targetUri,
  String? userAgent,
  required bool Function(String name) isEsaCookieName,
  EsaWebViewBuilder? webViewBuilder,
  EsaBrowserLauncher browserLauncher = launchUrl,
}) {
  if (webViewBuilder == null && esa_webview.usesPlatformNativeEsaWindow) {
    return esa_webview.showPlatformNativeEsaVerification(targetUri);
  }
  return Navigator.of(context, rootNavigator: true).push<List<Cookie>?>(
    MaterialPageRoute<List<Cookie>?>(
      fullscreenDialog: true,
      builder: (_) => EsaVerificationDialog(
        targetUri: targetUri,
        userAgent: userAgent,
        isEsaCookieName: isEsaCookieName,
        webViewBuilder: webViewBuilder,
        browserLauncher: browserLauncher,
      ),
    ),
  );
}

/// 跨平台 ESA 人机安全验证全屏模态页。
class EsaVerificationDialog extends StatefulWidget {
  const EsaVerificationDialog({
    super.key,
    required this.targetUri,
    this.userAgent,
    required this.isEsaCookieName,
    this.webViewBuilder,
    this.browserLauncher = launchUrl,
  });

  final Uri targetUri;
  final String? userAgent;
  final bool Function(String name) isEsaCookieName;
  final EsaWebViewBuilder? webViewBuilder;
  final EsaBrowserLauncher browserLauncher;

  @override
  State<EsaVerificationDialog> createState() => _EsaVerificationDialogState();
}

class _EsaVerificationDialogState extends State<EsaVerificationDialog> {
  EsaWebViewActions? _actions;
  int _progress = 0;
  bool _checking = false;
  bool _closing = false;
  bool _completed = false;

  bool get _hasWebView =>
      widget.webViewBuilder != null || esa_webview.isEsaWebViewSupported;

  void _finishWithCookies(List<Cookie> cookies) {
    if (_completed || !mounted) return;
    _completed = true;
    Navigator.of(context).pop<List<Cookie>?>(cookies);
  }

  /// 手动关闭前顺手做一次快速 Cookie 检查（400ms 超时兜底）：
  /// 若用户刚滑完就提前点了关闭，仍能把已签发的通行票据带回主应用。
  Future<void> _close() async {
    if (_completed || _closing || !mounted) return;
    _closing = true;
    List<Cookie>? rescued;
    final actions = _actions;
    if (actions != null) {
      try {
        final cookies = await Future<List<Cookie>?>.value(
          actions.checkCookies(),
        ).timeout(
          const Duration(milliseconds: 400),
          onTimeout: () => const <Cookie>[],
        );
        if (cookies != null && cookies.isNotEmpty) {
          rescued = cookies;
        }
      } on Object catch (e) {
        debugPrint('ESA close-time cookie check failed: $e');
        rescued = null;
      }
    }
    if (_completed || !mounted) return;
    _completed = true;
    Navigator.of(context).pop<List<Cookie>?>(rescued);
  }

  Future<void> _handleReload() async {
    await _actions?.reload();
  }

  Future<void> _handleManualCheck() async {
    if (_checking || _completed) return;
    final actions = _actions;
    if (actions == null) {
      S1SnackBar.show(
        context,
        message: '验证页面尚未加载完成，请稍候重试',
      );
      return;
    }

    setState(() => _checking = true);
    try {
      final cookies = await actions.checkCookies();
      if (!mounted || _completed) return;
      if (cookies != null && cookies.isNotEmpty) {
        _finishWithCookies(cookies);
        return;
      }
      S1SnackBar.show(
        context,
        message: '尚未检测到验证通过，请先完成滑块',
      );
    } finally {
      if (mounted) {
        setState(() => _checking = false);
      }
    }
  }

  Future<void> _openInBrowser() async {
    final launched = await widget.browserLauncher(
      widget.targetUri,
      mode: LaunchMode.externalApplication,
    );
    if (!launched && mounted) {
      S1SnackBar.show(
        context,
        message: '无法打开浏览器，请手动访问论坛完成验证',
        feedback: S1SnackBarFeedback.error,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    final builder =
        widget.webViewBuilder ?? esa_webview.buildEsaVerificationWebView;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _close();
        }
      },
      child: Scaffold(
        backgroundColor: S1Surface.page(scheme),
        appBar: AppBar(
          elevation: 0,
          scrolledUnderElevation: 0,
          automaticallyImplyLeading: false,
          backgroundColor: S1Surface.chrome(scheme),
          titleSpacing: 16,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '安全验证',
                style: textTheme.titleMedium,
              ),
              Text(
                'Stage1st 需要确认你是真人，完成滑块后将自动继续',
                style: textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
          actions: [
            if (_hasWebView)
              IconButton(
                onPressed: _actions == null ? null : _handleReload,
                icon: const Icon(Icons.refresh),
                tooltip: '刷新',
              ),
            IconButton(
              onPressed: _close,
              icon: const Icon(Icons.close),
              tooltip: '关闭',
            ),
          ],
          bottom: _hasWebView && _progress > 0 && _progress < 100
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(3),
                  child: LinearProgressIndicator(
                    value: _progress / 100,
                    minHeight: 3,
                  ),
                )
              : null,
        ),
        body: builder(
          context,
          targetUri: widget.targetUri,
          userAgent: widget.userAgent,
          isEsaCookieName: widget.isEsaCookieName,
          onProgressChanged: (progress) {
            if (!mounted || progress == _progress) return;
            setState(() => _progress = progress);
          },
          onVerified: _finishWithCookies,
          onActionsReady: (actions) {
            if (!mounted) return;
            setState(() => _actions = actions);
          },
          onOpenInBrowser: _openInBrowser,
        ),
        bottomNavigationBar: _hasWebView
            ? ColoredBox(
                color: S1BottomBarStyle.background(scheme),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                      child: FilledButton.icon(
                        onPressed: _checking ? null : _handleManualCheck,
                        icon: _checking
                            ? SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: scheme.onPrimary,
                                ),
                              )
                            : const Icon(Icons.verified_user_outlined),
                        label: Text(_checking ? '正在检查验证状态…' : '我已完成验证'),
                      ),
                    ),
                    const S1SystemBottomInset(),
                  ],
                ),
              )
            : const S1SystemBottomInset(),
      ),
    );
  }
}

/// Web / Linux 等不支持内置原生 Cookie Store WebView 平台的降级说明视图。
class EsaVerificationUnsupportedView extends StatelessWidget {
  const EsaVerificationUnsupportedView({
    super.key,
    required this.onOpenInBrowser,
  });

  final VoidCallback onOpenInBrowser;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.verified_user_outlined,
                size: 64,
                color: scheme.primary,
              ),
              const SizedBox(height: 16),
              Text(
                '当前平台不支持内置安全验证',
                style: textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                'Stage1st 正在要求完成安全验证。请先在系统浏览器中打开论坛完成滑块验证，再返回客户端重试。',
                style: textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: onOpenInBrowser,
                icon: const Icon(Icons.open_in_browser),
                label: const Text('在浏览器打开论坛'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
