import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/services/http_client.dart';
import 'package:s1er/services/s1_image_bytes_service.dart';
import 'package:s1er/services/s1_image_cache.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _RecordingCacheManager cacheManager;

  setUp(() {
    cacheManager = _RecordingCacheManager();
    S1ImageCache.debugSetManager(cacheManager);
  });

  tearDown(() {
    S1ImageCache.debugSetManager(null);
  });

  test('fetchBytes returns null on 404 without throwing', () async {
    final dio = Dio()..httpClientAdapter = _StatusAdapter(404);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final client = S1HttpClient.test(container, dio);
    final service = S1ImageBytesService(client);

    final bytes = await service.fetchBytes(
      'https://avatar.stage1st.com/000/57/50/24_avatar_small.jpg',
    );
    expect(bytes, isNull);
  });

  test('fetchBytes returns null on 403 without throwing', () async {
    final dio = Dio()..httpClientAdapter = _StatusAdapter(403);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final client = S1HttpClient.test(container, dio);
    final service = S1ImageBytesService(client);

    final bytes = await service.fetchBytes(
      'https://img.stage1st.com/forum/202607/25/085644hdozxjkxmi5gma7f.png',
    );
    expect(bytes, isNull);
  });

  test('fetchBytes rejects HTTP 200 ESA HTML challenge and does not cache it',
      () async {
    final dio = Dio()
      ..httpClientAdapter = _BytesAdapter(
        bytes: utf8.encode('<!doctype html><html><body>ESA</body></html>'),
        headers: {
          'content-type': ['text/html; charset=utf-8'],
          'x-tengine-error': ['denied by http_security_level'],
        },
      );
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final client = S1HttpClient.test(container, dio);
    final service = S1ImageBytesService(client);

    final bytes = await service.fetchBytes(
      'https://stage1st.com/2b/static/image/smiley/face2017/001.png',
    );
    expect(bytes, isNull);
    expect(cacheManager.putUrls, isEmpty);
  });

  test('fetchBytes caches and returns valid PNG bytes', () async {
    final pngBytes = Uint8List.fromList([
      0x89,
      0x50,
      0x4E,
      0x47,
      0x0D,
      0x0A,
      0x1A,
      0x0A,
    ]);
    final dio = Dio()
      ..httpClientAdapter = _BytesAdapter(
        bytes: pngBytes,
        headers: {
          'content-type': ['image/png'],
        },
      );
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final client = S1HttpClient.test(container, dio);
    final service = S1ImageBytesService(client);

    const url = 'https://stage1st.com/2b/static/image/smiley/face2017/001.png';
    final bytes = await service.fetchBytes(url);
    expect(bytes, pngBytes);
    expect(cacheManager.putUrls, [url]);
  });

  test('looksLikeHtml detects HTML payloads but accepts binary and SVG', () {
    expect(
      S1ImageBytesService.looksLikeHtml(
        Uint8List.fromList(utf8.encode('<!doctypehtml><html></html>')),
      ),
      isTrue,
    );
    expect(
      S1ImageBytesService.looksLikeHtml(
        Uint8List.fromList(
          utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>'),
        ),
      ),
      isFalse,
    );
    expect(
      S1ImageBytesService.looksLikeHtml(
        Uint8List.fromList([0x89, 0x50, 0x4E, 0x47]),
      ),
      isFalse,
    );
  });
}

class _RecordingCacheManager implements CacheManager {
  final List<String> putUrls = [];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #getFileFromCache) {
      return Future<FileInfo?>.value(null);
    }
    if (invocation.memberName == #putFile) {
      putUrls.add(invocation.positionalArguments.first as String);
      return Future<void>.value();
    }
    return null;
  }
}

class _StatusAdapter implements HttpClientAdapter {
  _StatusAdapter(this.statusCode);

  final int statusCode;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString('', statusCode);
  }
}

class _BytesAdapter implements HttpClientAdapter {
  _BytesAdapter({required this.bytes, required this.headers});

  final List<int> bytes;
  final Map<String, List<String>> headers;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromBytes(bytes, 200, headers: headers);
  }
}
