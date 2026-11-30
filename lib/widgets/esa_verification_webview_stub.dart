import 'package:cookie_jar/cookie_jar.dart';
import 'package:flutter/widgets.dart';

import 'esa_verification_dialog.dart';

/// Web 端无法直接读取跨域 HttpOnly Cookie，降级到外部浏览器提示视图。
bool get isEsaWebViewSupported => false;

bool get usesPlatformNativeEsaWindow => false;

Future<List<Cookie>?> showPlatformNativeEsaVerification(Uri targetUri) async =>
    null;

Widget buildEsaVerificationWebView(
  BuildContext context, {
  required Uri targetUri,
  required String? userAgent,
  required bool Function(String name) isEsaCookieName,
  required void Function(int progress) onProgressChanged,
  required void Function(List<Cookie> cookies) onVerified,
  required void Function(EsaWebViewActions actions) onActionsReady,
  required VoidCallback onOpenInBrowser,
}) {
  return EsaVerificationUnsupportedView(onOpenInBrowser: onOpenInBrowser);
}
