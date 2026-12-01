import 'package:cookie_jar/cookie_jar.dart';
import 'package:flutter/widgets.dart';

import 'esa_verification_dialog.dart';

/// Web 端无法直接读取跨域 HttpOnly Cookie，降级到外部浏览器提示视图。
bool get isEsaWebViewSupported => false;

bool get usesPlatformNativeEsaWindow => false;

Future<EsaNativeWindowResult> showPlatformNativeEsaVerification(
  Uri targetUri, {
  required bool darkMode,
}) async =>
    const EsaNativeWindowResult();

Future<void> bringPlatformNativeEsaToFront() async {}

Future<void> cancelPlatformNativeEsaVerification() async {}

Widget buildEsaVerificationWebView(
  BuildContext context, {
  required Uri targetUri,
  required String? userAgent,
  required bool Function(String name) isEsaCookieName,
  required void Function(int progress) onProgressChanged,
  required void Function(EsaWebViewLoadState state) onLoadStateChanged,
  required void Function(List<Cookie> cookies) onVerified,
  required void Function(EsaWebViewActions actions) onActionsReady,
  required VoidCallback onOpenInBrowser,
}) {
  return EsaVerificationUnsupportedView(onOpenInBrowser: onOpenInBrowser);
}
