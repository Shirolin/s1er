import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'http_client.dart';
import 's1_image_cache.dart';
import 'talker.dart';

class S1ImageBytesService {
  S1ImageBytesService(this._httpClient);

  final S1HttpClient _httpClient;

  /// 判断响应字节是否为 HTML（如 ESA 人机验证页或错误页），避免误当图片缓存。
  static bool looksLikeHtml(Uint8List bytes) {
    if (bytes.isEmpty) return true;
    var i = 0;
    // Skip UTF-8 BOM if present.
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      i = 3;
    }
    while (i < bytes.length &&
        (bytes[i] == 0x20 ||
            bytes[i] == 0x09 ||
            bytes[i] == 0x0A ||
            bytes[i] == 0x0D)) {
      i++;
    }
    if (i >= bytes.length || bytes[i] != 0x3C /* '<' */) return false;
    final end = (i + 16 < bytes.length) ? i + 16 : bytes.length;
    final prefix =
        ascii.decode(bytes.sublist(i, end), allowInvalid: true).toLowerCase();
    return prefix.startsWith('<!doctype') ||
        prefix.startsWith('<html') ||
        prefix.startsWith('<head') ||
        prefix.startsWith('<script');
  }

  static bool _isRejectedResponse(Response<dynamic> response, Uint8List bytes) {
    if (bytes.isEmpty) return true;
    final tengineError =
        (response.headers['x-tengine-error'] ?? const <String>[])
            .join(',')
            .toLowerCase();
    if (tengineError.contains('http_security_level')) return true;

    final contentType = (response.headers['content-type'] ?? const <String>[])
        .join(',')
        .toLowerCase();
    if (contentType.startsWith('text/')) return true;

    return looksLikeHtml(bytes);
  }

  Future<Uint8List?> fetchBytes(String url) async {
    Uint8List? disk;
    try {
      disk = await S1ImageCache.getBytes(url);
    } catch (e, st) {
      talker.handle(e, st, 'Read image cache failed: $url');
    }
    if (disk != null && !looksLikeHtml(disk)) return disk;
    if (!_httpClient.isInitialized) return null;

    try {
      final response = await _httpClient.get(
        url,
        options: Options(responseType: ResponseType.bytes),
      );
      final raw = response.data;
      final bytes = switch (raw) {
        Uint8List value => value,
        List<int> value => Uint8List.fromList(value),
        _ => null,
      };
      if (bytes == null || _isRejectedResponse(response, bytes)) {
        talker.warning('Rejected non-image bytes response: $url');
        return null;
      }

      await S1ImageCache.putBytes(url, bytes);
      return bytes;
    } on DioException catch (e, st) {
      // 403 = CDN/源站拒未登录或防盗链；404 = 缺失附件/头像。
      // 其它网络错误同样非致命 — 调用方在 bytes == null 时渲染占位。
      final code = e.response?.statusCode;
      if (code == 403 || code == 404) {
        talker.warning('Fetch image bytes failed ($code): $url');
      } else {
        talker.handle(e, st, 'Fetch image bytes failed: $url');
      }
      return null;
    } catch (e, st) {
      talker.handle(e, st, 'Fetch image bytes failed: $url');
      return null;
    }
  }
}
