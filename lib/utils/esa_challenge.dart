import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import '../config/api_config.dart';

/// 阿里云 ESA 人机安全验证响应检测与通行 Cookie 过滤工具。
class EsaChallengeDetector {
  EsaChallengeDetector._();

  static const String verificationUrl =
      '${ApiConfig.baseUrl}/forum.php?mobile=2';

  static const Set<int> _challengeStatusCodes = {200, 403, 405, 503};

  static const List<String> _htmlChallengeMarkers = [
    'window._waf_is_mobile',
    'alibaba cloud esa',
    'please slide to verify',
  ];

  /// 判断响应是否被阿里云 ESA 人机验证拦截。
  ///
  /// 同时兼容 HTTP 200 与 403/405/503：
  /// - 响应头 `x-tengine-error` 含 `http_security_level`；或
  /// - 响应头 `server` 含 `esa` 且 HTML 正文包含 ESA 滑块页特征。
  /// 二进制响应（`List<int>`）返回 `false`，不误判 Discuz 维护页或普通 JSON 响应。
  static bool isChallengeResponse(Response<dynamic> response) {
    if (response.data is List<int>) return false;

    final statusCode = response.statusCode;
    if (statusCode != null && !_challengeStatusCodes.contains(statusCode)) {
      return false;
    }

    final tengineError = _headerValue(response.headers, 'x-tengine-error');
    if (tengineError.contains('http_security_level')) {
      return true;
    }

    final server = _headerValue(response.headers, 'server');
    if (!server.contains('esa')) {
      return false;
    }

    final data = response.data;
    if (data is! String || data.isEmpty) {
      return false;
    }

    final contentType = _headerValue(response.headers, 'content-type');
    if (contentType.isNotEmpty && !contentType.contains('html')) {
      return false;
    }

    final trimmed = data.trimLeft();
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      return false;
    }

    final lowerBody = data.toLowerCase();
    for (final marker in _htmlChallengeMarkers) {
      if (lowerBody.contains(marker)) {
        return true;
      }
    }
    return false;
  }

  /// 判断 Dio 异常中的响应是否被阿里云 ESA 人机验证拦截。
  static bool isChallengeError(DioException error) {
    final response = error.response;
    if (response == null) return false;
    return isChallengeResponse(response);
  }

  /// 判断 Cookie 名称是否属于 ESA 通行证 Cookie。
  static bool isEsaCookieName(String name) {
    final trimmed = name.trim();
    return trimmed == 'acw_tc' ||
        trimmed == 'cdn_sec_tc' ||
        trimmed == 'acw_sc__v3' ||
        trimmed.startsWith('acw_sc__');
  }

  /// 过滤出非空的 ESA 通行证 Cookie 列表。
  static List<Cookie> filterEsaCookies(Iterable<Cookie> cookies) {
    return cookies
        .where(
          (cookie) => isEsaCookieName(cookie.name) && cookie.value.isNotEmpty,
        )
        .toList(growable: false);
  }

  static String _headerValue(Headers headers, String name) {
    final values = headers[name];
    if (values == null || values.isEmpty) return '';
    return values.join(',').toLowerCase();
  }
}
