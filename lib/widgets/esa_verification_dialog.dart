import 'dart:async';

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

/// Windows 独立原生验证窗口运行结果。
class EsaNativeWindowResult {
  const EsaNativeWindowResult({
    this.cookies,
    this.unavailableReason,
  });

  final List<Cookie>? cookies;
  final String? unavailableReason;
}

/// 平台原生验证窗口启动器（仅 Windows 默认使用；测试可注入桩）。
typedef EsaNativeWindowRunner = Future<EsaNativeWindowResult> Function(
  Uri targetUri, {
  required bool darkMode,
});

/// 内置验证 WebView 的页面阶段。
enum EsaWebViewLoadPhase {
  loading,
  ready,
  verifying,
  error,
}

/// 内置验证 WebView 向外壳汇报的加载状态。
class EsaWebViewLoadState {
  const EsaWebViewLoadState(this.phase, {this.errorMessage});

  const EsaWebViewLoadState.loading()
      : phase = EsaWebViewLoadPhase.loading,
        errorMessage = null;

  const EsaWebViewLoadState.ready()
      : phase = EsaWebViewLoadPhase.ready,
        errorMessage = null;

  const EsaWebViewLoadState.verifying()
      : phase = EsaWebViewLoadPhase.verifying,
        errorMessage = null;

  const EsaWebViewLoadState.error(String message)
      : phase = EsaWebViewLoadPhase.error,
        errorMessage = message;

  final EsaWebViewLoadPhase phase;
  final String? errorMessage;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is EsaWebViewLoadState &&
          phase == other.phase &&
          errorMessage == other.errorMessage;

  @override
  int get hashCode => Object.hash(phase, errorMessage);
}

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
  required void Function(EsaWebViewLoadState state) onLoadStateChanged,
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

/// 打开跨平台 ESA 人机安全验证视图。
///
/// - Android / iOS / macOS：全屏展示 `InAppWebView` 由用户亲手完成滑块，
///   验证通过后抢先截断论坛网页加载并展示原生通过过渡态，返回 ESA Cookie 列表；
/// - Windows：拉起原生无 CDP WebView2 独立窗口，同时在主窗口展示轻量状态伴随弹窗，
///   支持一键唤起验证窗口、取消，以及 WebView2 不可用时的浏览器降级引导；
/// - Web / Linux：展示友好降级提示，提供「在浏览器打开论坛」按钮；
/// - 用户手动关闭返回 `null`。
Future<List<Cookie>?> showEsaVerificationDialog(
  BuildContext context, {
  required Uri targetUri,
  String? userAgent,
  required bool Function(String name) isEsaCookieName,
  EsaWebViewBuilder? webViewBuilder,
  EsaBrowserLauncher browserLauncher = launchUrl,
  EsaNativeWindowRunner? nativeWindowRunner,
  Future<void> Function()? onBringNativeWindowToFront,
  Future<void> Function()? onCancelNativeWindow,
}) {
  final useNativeWindow = nativeWindowRunner != null ||
      (webViewBuilder == null && esa_webview.usesPlatformNativeEsaWindow);
  if (useNativeWindow) {
    return _showWindowsCompanionDialog(
      context,
      targetUri: targetUri,
      browserLauncher: browserLauncher,
      nativeWindowRunner:
          nativeWindowRunner ?? esa_webview.showPlatformNativeEsaVerification,
      onBringToFront: onBringNativeWindowToFront ??
          esa_webview.bringPlatformNativeEsaToFront,
      onCancelNativeWindow: onCancelNativeWindow ??
          esa_webview.cancelPlatformNativeEsaVerification,
    );
  }

  final resultCompleter = Completer<List<Cookie>?>();
  void deliverResult(List<Cookie>? cookies) {
    if (!resultCompleter.isCompleted) {
      resultCompleter.complete(cookies);
    }
  }

  final routeFuture =
      Navigator.of(context, rootNavigator: true).push<List<Cookie>?>(
    MaterialPageRoute<List<Cookie>?>(
      fullscreenDialog: true,
      builder: (_) => EsaVerificationDialog(
        targetUri: targetUri,
        userAgent: userAgent,
        isEsaCookieName: isEsaCookieName,
        webViewBuilder: webViewBuilder,
        browserLauncher: browserLauncher,
        onResultDelivered: deliverResult,
      ),
    ),
  );
  routeFuture.then(deliverResult, onError: (_, __) => deliverResult(null));
  return resultCompleter.future;
}

Future<List<Cookie>?> _showWindowsCompanionDialog(
  BuildContext context, {
  required Uri targetUri,
  required EsaBrowserLauncher browserLauncher,
  required EsaNativeWindowRunner nativeWindowRunner,
  required Future<void> Function() onBringToFront,
  required Future<void> Function() onCancelNativeWindow,
}) {
  final resultCompleter = Completer<List<Cookie>?>();
  void deliverResult(List<Cookie>? cookies) {
    if (!resultCompleter.isCompleted) {
      resultCompleter.complete(cookies);
    }
  }

  final dialogFuture = showDialog<List<Cookie>?>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: false,
    builder: (_) => _WindowsEsaCompanionDialog(
      targetUri: targetUri,
      browserLauncher: browserLauncher,
      nativeWindowRunner: nativeWindowRunner,
      onBringToFront: onBringToFront,
      onCancelNativeWindow: onCancelNativeWindow,
      onResultDelivered: deliverResult,
    ),
  );
  dialogFuture.then(deliverResult, onError: (_, __) => deliverResult(null));
  return resultCompleter.future;
}

class _WindowsEsaCompanionDialog extends StatefulWidget {
  const _WindowsEsaCompanionDialog({
    required this.targetUri,
    required this.browserLauncher,
    required this.nativeWindowRunner,
    required this.onBringToFront,
    required this.onCancelNativeWindow,
    required this.onResultDelivered,
  });

  final Uri targetUri;
  final EsaBrowserLauncher browserLauncher;
  final EsaNativeWindowRunner nativeWindowRunner;
  final Future<void> Function() onBringToFront;
  final Future<void> Function() onCancelNativeWindow;
  final ValueChanged<List<Cookie>?> onResultDelivered;

  @override
  State<_WindowsEsaCompanionDialog> createState() =>
      _WindowsEsaCompanionDialogState();
}

class _WindowsEsaCompanionDialogState
    extends State<_WindowsEsaCompanionDialog> {
  bool _completed = false;
  bool _cancelling = false;
  String? _unavailableReason;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_launchNativeWindow());
      }
    });
  }

  void _dismissWithResult(List<Cookie>? result) {
    if (_completed || !mounted) return;
    _completed = true;
    widget.onResultDelivered(result);

    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    if (route == null || route.isCurrent) {
      navigator.pop<List<Cookie>?>(result);
    } else if (route.isActive) {
      navigator.removeRoute(route);
    }
  }

  Future<void> _launchNativeWindow() async {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    try {
      final outcome = await widget.nativeWindowRunner(
        widget.targetUri,
        darkMode: isDark,
      );
      if (!mounted || _completed) return;
      if (outcome.unavailableReason != null) {
        setState(() {
          _unavailableReason = outcome.unavailableReason;
          _cancelling = false;
        });
        return;
      }
      final cookies = outcome.cookies;
      _dismissWithResult(
        cookies != null && cookies.isNotEmpty ? cookies : null,
      );
    } on Object catch (e) {
      debugPrint('Windows companion ESA launch failed: $e');
      if (!mounted || _completed) return;
      setState(() {
        _unavailableReason = '无法启动内置验证窗口';
        _cancelling = false;
      });
    }
  }

  Future<void> _handleCancel() async {
    if (_completed || _cancelling) return;
    if (_unavailableReason != null) {
      _dismissWithResult(null);
      return;
    }
    setState(() => _cancelling = true);
    try {
      await widget.onCancelNativeWindow();
    } on Object catch (e) {
      debugPrint('Windows ESA cancel failed: $e');
      _dismissWithResult(null);
    }
  }

  Future<void> _handleOpenInBrowser() async {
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
    final unavailable = _unavailableReason != null;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          unawaited(_handleCancel());
        }
      },
      child: AlertDialog(
        constraints: const BoxConstraints(maxWidth: 400),
        title: Row(
          children: [
            Icon(
              unavailable
                  ? Icons.error_outline_rounded
                  : Icons.verified_user_outlined,
              color: unavailable ? scheme.error : scheme.primary,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                unavailable ? '无法打开内置验证窗口' : '正在进行安全验证',
                style: textTheme.titleLarge,
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              unavailable
                  ? '未检测到可用的 WebView2 运行时或初始化失败，请改用系统浏览器访问 Stage1st 完成验证，再返回客户端重试。'
                  : '请在弹出的验证窗口中完成滑块验证，验证通过后将自动关闭并返回。',
              style: textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (!unavailable) ...[
              const SizedBox(height: 16),
              const ClipRRect(
                borderRadius: S1Shape.full,
                child: LinearProgressIndicator(minHeight: 3),
              ),
            ],
          ],
        ),
        actions: unavailable
            ? [
                TextButton(
                  onPressed: () => _dismissWithResult(null),
                  child: const Text('关闭'),
                ),
                FilledButton.icon(
                  onPressed: _handleOpenInBrowser,
                  icon: const Icon(Icons.open_in_browser),
                  label: const Text('在浏览器打开论坛'),
                ),
              ]
            : [
                TextButton(
                  onPressed: _cancelling ? null : _handleCancel,
                  child: Text(_cancelling ? '正在关闭…' : '取消'),
                ),
                FilledButton.tonalIcon(
                  onPressed: _cancelling
                      ? null
                      : () => unawaited(widget.onBringToFront()),
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('切到验证窗口'),
                ),
              ],
      ),
    );
  }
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
    this.onResultDelivered,
  });

  final Uri targetUri;
  final String? userAgent;
  final bool Function(String name) isEsaCookieName;
  final EsaWebViewBuilder? webViewBuilder;
  final EsaBrowserLauncher browserLauncher;
  final ValueChanged<List<Cookie>?>? onResultDelivered;

  @override
  State<EsaVerificationDialog> createState() => _EsaVerificationDialogState();
}

class _EsaVerificationDialogState extends State<EsaVerificationDialog>
    with SingleTickerProviderStateMixin {
  static const Duration _slowLoadThreshold = Duration(seconds: 8);
  static const Duration _verifiedTransitionDuration =
      Duration(milliseconds: 350);

  late final AnimationController _verifiedController;
  late EsaWebViewLoadState _loadState;
  EsaWebViewActions? _actions;
  Timer? _slowLoadTimer;
  int _progress = 0;
  bool _slowLoadHint = false;
  bool _checking = false;
  bool _closing = false;
  bool _verified = false;
  bool _completed = false;
  List<Cookie>? _verifiedCookies;

  bool get _hasWebView =>
      widget.webViewBuilder != null || esa_webview.isEsaWebViewSupported;

  @override
  void initState() {
    super.initState();
    _loadState = widget.webViewBuilder == null && _hasWebView
        ? const EsaWebViewLoadState.loading()
        : const EsaWebViewLoadState.ready();
    _verifiedController = AnimationController(
      vsync: this,
      duration: _verifiedTransitionDuration,
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed) {
          _dismissWithResult(_verifiedCookies);
        }
      });
    if (_loadState.phase == EsaWebViewLoadPhase.loading) {
      _armSlowLoadTimer();
    }
  }

  @override
  void dispose() {
    _cancelSlowLoadTimer();
    _verifiedController.dispose();
    super.dispose();
  }

  void _armSlowLoadTimer() {
    _cancelSlowLoadTimer();
    _slowLoadTimer = Timer(_slowLoadThreshold, () {
      if (!mounted ||
          _verified ||
          _loadState.phase != EsaWebViewLoadPhase.loading) {
        return;
      }
      setState(() => _slowLoadHint = true);
    });
  }

  void _cancelSlowLoadTimer() {
    _slowLoadTimer?.cancel();
    _slowLoadTimer = null;
  }

  void _handleLoadStateChanged(EsaWebViewLoadState next) {
    if (!mounted || _verified || next == _loadState) return;
    if (next.phase == EsaWebViewLoadPhase.loading) {
      _armSlowLoadTimer();
    } else {
      _cancelSlowLoadTimer();
    }
    setState(() {
      _loadState = next;
      if (next.phase != EsaWebViewLoadPhase.loading) {
        _slowLoadHint = false;
      }
    });
  }

  /// 安全关闭当前验证路由：若上方意外叠有其他弹窗，则仅精准移除自身路由，
  /// 绝不误 pop 栈顶弹窗导致界面错位或卡死。
  void _dismissWithResult(List<Cookie>? result) {
    if (_completed || !mounted) return;
    _completed = true;
    _cancelSlowLoadTimer();
    widget.onResultDelivered?.call(result);

    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    if (route == null || route.isCurrent) {
      navigator.pop<List<Cookie>?>(result);
    } else if (route.isActive) {
      navigator.removeRoute(route);
    }
  }

  /// 检测到验证通过后先呈现短暂的原生通过过渡遮罩，避免闪现论坛网页并给予明确反馈。
  void _finishWithCookies(List<Cookie> cookies) {
    if (_completed || _verified || !mounted) return;
    _verified = true;
    _verifiedCookies = cookies;
    _cancelSlowLoadTimer();
    setState(() {});
    _verifiedController.forward(from: 0);
  }

  /// 手动关闭前顺手做一次快速 Cookie 检查（400ms 超时兜底）：
  /// 若用户刚滑完就提前点了关闭，仍能把已签发的通行票据带回主应用。
  Future<void> _close() async {
    if (_completed || _closing || !mounted) return;
    if (_verified) {
      _dismissWithResult(_verifiedCookies);
      return;
    }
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
    _dismissWithResult(rescued);
  }

  Future<void> _handleReload() async {
    if (_verified) return;
    _handleLoadStateChanged(const EsaWebViewLoadState.loading());
    await _actions?.reload();
  }

  Future<void> _handleManualCheck() async {
    if (_checking || _completed || _verified) return;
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
      if (!mounted || _completed || _verified) return;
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

  Widget? _buildStateOverlay(ColorScheme scheme, TextTheme textTheme) {
    if (!_hasWebView) return null;
    if (_verified) {
      return _EsaVerifiedOverlay(
        animation: _verifiedController,
        scheme: scheme,
        textTheme: textTheme,
      );
    }
    return switch (_loadState.phase) {
      EsaWebViewLoadPhase.ready => null,
      EsaWebViewLoadPhase.loading => _EsaLoadingOverlay(
          scheme: scheme,
          textTheme: textTheme,
          title: '正在加载安全验证…',
          subtitle: _slowLoadHint ? '网络响应较慢，可检查网络或重新加载' : '请稍候，验证页就绪后完成滑块即可',
          showRetryAction: _slowLoadHint && _actions != null,
          onRetry: _handleReload,
        ),
      EsaWebViewLoadPhase.verifying => _EsaLoadingOverlay(
          scheme: scheme,
          textTheme: textTheme,
          title: '正在确认验证结果…',
          subtitle: '请稍候，即将自动返回论坛',
        ),
      EsaWebViewLoadPhase.error => _EsaErrorOverlay(
          scheme: scheme,
          textTheme: textTheme,
          detail: _loadState.errorMessage,
          onReload: _actions == null ? null : _handleReload,
          onOpenInBrowser: _openInBrowser,
        ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    final builder =
        widget.webViewBuilder ?? esa_webview.buildEsaVerificationWebView;

    final showTopProgress = _hasWebView &&
        !_verified &&
        (_loadState.phase == EsaWebViewLoadPhase.loading ||
            _loadState.phase == EsaWebViewLoadPhase.verifying ||
            (_progress > 0 && _progress < 100));
    final double? progressValue =
        _loadState.phase == EsaWebViewLoadPhase.verifying
            ? null
            : (_progress > 0 && _progress < 100 ? _progress / 100 : null);

    final stateOverlay = _buildStateOverlay(scheme, textTheme);
    final manualCheckDisabled = _checking ||
        _verified ||
        _loadState.phase == EsaWebViewLoadPhase.loading ||
        _loadState.phase == EsaWebViewLoadPhase.verifying ||
        _loadState.phase == EsaWebViewLoadPhase.error;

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
                '完成滑块后将自动返回',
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
                onPressed: _actions == null || _verified ? null : _handleReload,
                icon: const Icon(Icons.refresh),
                tooltip: '刷新',
              ),
            IconButton(
              onPressed: _close,
              icon: const Icon(Icons.close),
              tooltip: '关闭',
            ),
          ],
          bottom: showTopProgress
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(3),
                  child: LinearProgressIndicator(
                    value: progressValue,
                    minHeight: 3,
                  ),
                )
              : null,
        ),
        body: Stack(
          fit: StackFit.expand,
          children: [
            builder(
              context,
              targetUri: widget.targetUri,
              userAgent: widget.userAgent,
              isEsaCookieName: widget.isEsaCookieName,
              onProgressChanged: (progress) {
                if (!mounted || progress == _progress) return;
                setState(() => _progress = progress);
              },
              onLoadStateChanged: _handleLoadStateChanged,
              onVerified: _finishWithCookies,
              onActionsReady: (actions) {
                if (!mounted) return;
                setState(() => _actions = actions);
              },
              onOpenInBrowser: _openInBrowser,
            ),
            if (stateOverlay != null) Positioned.fill(child: stateOverlay),
          ],
        ),
        bottomNavigationBar: _hasWebView && !_verified
            ? ColoredBox(
                color: S1BottomBarStyle.background(scheme),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '滑块通过后未自动返回？',
                              style: textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          OutlinedButton.icon(
                            onPressed:
                                manualCheckDisabled ? null : _handleManualCheck,
                            icon: _checking
                                ? SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: scheme.primary,
                                    ),
                                  )
                                : const Icon(
                                    Icons.verified_user_outlined,
                                    size: 18,
                                  ),
                            label: Text(_checking ? '检查中…' : '我已完成验证'),
                          ),
                        ],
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

class _EsaLoadingOverlay extends StatelessWidget {
  const _EsaLoadingOverlay({
    required this.scheme,
    required this.textTheme,
    required this.title,
    required this.subtitle,
    this.showRetryAction = false,
    this.onRetry,
  });

  final ColorScheme scheme;
  final TextTheme textTheme;
  final String title;
  final String subtitle;
  final bool showRetryAction;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: S1Surface.page(scheme),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 320),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 36,
                  height: 36,
                  child: CircularProgressIndicator(
                    strokeWidth: 3,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  title,
                  style: textTheme.titleSmall,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 6),
                Text(
                  subtitle,
                  style: textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
                if (showRetryAction && onRetry != null) ...[
                  const SizedBox(height: 16),
                  OutlinedButton.icon(
                    onPressed: onRetry,
                    icon: const Icon(Icons.refresh),
                    label: const Text('重新加载'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EsaErrorOverlay extends StatelessWidget {
  const _EsaErrorOverlay({
    required this.scheme,
    required this.textTheme,
    this.detail,
    this.onReload,
    required this.onOpenInBrowser,
  });

  final ColorScheme scheme;
  final TextTheme textTheme;
  final String? detail;
  final VoidCallback? onReload;
  final VoidCallback onOpenInBrowser;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: S1Surface.page(scheme),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.wifi_off_rounded,
                  size: 52,
                  color: scheme.error,
                ),
                const SizedBox(height: 16),
                Text(
                  '验证页面加载失败',
                  style: textTheme.titleMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  detail != null && detail!.trim().isNotEmpty
                      ? detail!
                      : '网络连接异常或响应超时，请稍后重试',
                  style: textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    if (onReload != null)
                      FilledButton.icon(
                        onPressed: onReload,
                        icon: const Icon(Icons.refresh),
                        label: const Text('重新加载'),
                      ),
                    OutlinedButton.icon(
                      onPressed: onOpenInBrowser,
                      icon: const Icon(Icons.open_in_browser),
                      label: const Text('浏览器打开'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EsaVerifiedOverlay extends StatelessWidget {
  const _EsaVerifiedOverlay({
    required this.animation,
    required this.scheme,
    required this.textTheme,
  });

  final Animation<double> animation;
  final ColorScheme scheme;
  final TextTheme textTheme;

  @override
  Widget build(BuildContext context) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
    );
    final scale = Tween<double>(begin: 0.86, end: 1.0).animate(curved);

    return ColoredBox(
      color: S1Surface.page(scheme),
      child: Center(
        child: FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: scale,
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.check_rounded,
                      size: 36,
                      color: scheme.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    '安全验证已通过',
                    style: textTheme.titleMedium,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '正在返回论坛…',
                    style: textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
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
