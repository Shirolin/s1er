import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/config/env_config.dart';

import '../../scripts/proxy_server.dart';

/// Sends a raw HTTP/1.1 request over a loopback TCP socket so we can set
/// arbitrary `Host`, `Origin`, `Sec-Fetch-Site`, and token headers verbatim.
Future<({int statusCode, Map<String, String> headers, String body})>
    _sendRawHttpRequest({
  required int port,
  required String method,
  required String path,
  required Map<String, String> headers,
  String body = '',
}) async {
  final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
  try {
    final buf = StringBuffer()..write('$method $path HTTP/1.1\r\n');
    for (final entry in headers.entries) {
      buf.write('${entry.key}: ${entry.value}\r\n');
    }
    if (body.isNotEmpty) {
      final bodyBytes = utf8.encode(body);
      buf.write('Content-Length: ${bodyBytes.length}\r\n');
    }
    buf.write('Connection: close\r\n\r\n');
    if (body.isNotEmpty) {
      buf.write(body);
    }
    socket.add(utf8.encode(buf.toString()));
    await socket.flush();

    final raw = await socket
        .fold<List<int>>(
          [],
          (acc, chunk) => acc..addAll(chunk),
        )
        .timeout(const Duration(seconds: 5));
    final text = utf8.decode(raw, allowMalformed: true);
    final splitIdx = text.indexOf('\r\n\r\n');
    final head = splitIdx >= 0 ? text.substring(0, splitIdx) : text;
    final respBody = splitIdx >= 0 ? text.substring(splitIdx + 4) : '';
    final lines = head.split('\r\n');
    final statusParts = lines.first.split(' ');
    final statusCode = int.parse(statusParts[1]);
    final respHeaders = <String, String>{};
    for (final line in lines.skip(1)) {
      final colon = line.indexOf(':');
      if (colon > 0) {
        respHeaders[line.substring(0, colon).trim().toLowerCase()] =
            line.substring(colon + 1).trim();
      }
    }
    return (statusCode: statusCode, headers: respHeaders, body: respBody);
  } finally {
    await socket.close();
  }
}

void main() {
  group('rewriteProxyLocation', () {
    final upstream = Uri.parse(
      'https://stage1st.com/2b/search.php?searchsubmit=yes&mod=forum',
    );

    test('rewrites a same-origin relative redirect through local proxy', () {
      final result = rewriteProxyLocation(
        '/2b/search.php?mod=forum&searchid=123',
        upstream,
      );

      expect(
        result,
        'http://localhost:19080/2b/search.php?mod=forum&searchid=123',
      );
    });

    test('rewrites a same-origin absolute redirect', () {
      final result = rewriteProxyLocation(
        'https://stage1st.com/2b/thread-1-1-1.html',
        upstream,
      );

      expect(result, 'http://localhost:19080/2b/thread-1-1-1.html');
    });

    test('rejects redirects to another host', () {
      expect(
        rewriteProxyLocation('https://example.com/path', upstream),
        isNull,
      );
    });

    test('ignores a missing location header', () {
      expect(rewriteProxyLocation(null, upstream), isNull);
    });
  });

  group('request guard helpers', () {
    test('isAllowedHost accepts exact loopback hostnames with matching port',
        () {
      expect(isAllowedHost('localhost:19080', port: 19080), isTrue);
      expect(isAllowedHost('LOCALHOST:19080', port: 19080), isTrue);
      expect(isAllowedHost('127.0.0.1:19080', port: 19080), isTrue);
      expect(isAllowedHost('[::1]:19080', port: 19080), isTrue);
    });

    test('isAllowedHost rejects non-loopback hosts and mismatched ports', () {
      expect(isAllowedHost(null, port: 19080), isFalse);
      expect(isAllowedHost('', port: 19080), isFalse);
      expect(isAllowedHost('localhost', port: 19080), isFalse);
      expect(isAllowedHost('localhost:19081', port: 19080), isFalse);
      expect(isAllowedHost('untrusted.example:19080', port: 19080), isFalse);
      expect(isAllowedHost('localhost.evil:19080', port: 19080), isFalse);
      expect(isAllowedHost('127.0.0.2:19080', port: 19080), isFalse);
    });

    test('isAllowedOrigin accepts missing or localhost origins only', () {
      expect(isAllowedOrigin(null), isTrue);
      expect(isAllowedOrigin('http://localhost'), isTrue);
      expect(isAllowedOrigin('http://localhost:8080'), isTrue);
      expect(isAllowedOrigin('https://untrusted.example'), isFalse);
      expect(isAllowedOrigin('http://localhost.evil.com:8080'), isFalse);
      expect(isAllowedOrigin('https://localhost:8080'), isFalse);
      expect(isAllowedOrigin('null'), isFalse);
      expect(isAllowedOrigin(''), isFalse);
    });

    test('isCrossSiteFetch detects cross-site regardless of case', () {
      expect(isCrossSiteFetch('cross-site'), isTrue);
      expect(isCrossSiteFetch('Cross-Site'), isTrue);
      expect(isCrossSiteFetch('same-origin'), isFalse);
      expect(isCrossSiteFetch('same-site'), isFalse);
      expect(isCrossSiteFetch('none'), isFalse);
      expect(isCrossSiteFetch(null), isFalse);
    });

    test('constantTimeEquals compares strings accurately', () {
      expect(
        constantTimeEquals('secret-token-123', 'secret-token-123'),
        isTrue,
      );
      expect(constantTimeEquals('', ''), isTrue);
      expect(
        constantTimeEquals('secret-token-123', 'secret-token-124'),
        isFalse,
      );
      expect(constantTimeEquals('short', 'much-longer-token'), isFalse);
      expect(constantTimeEquals('much-longer-token', 'short'), isFalse);
      expect(constantTimeEquals('', 'non-empty'), isFalse);
    });
  });

  group('LocalProxyServer security enforcement', () {
    late HttpServer httpServer;
    late ServerSocket upstreamSink;
    late LocalProxyServer proxy;
    late int upstreamConnectCount;
    const testToken = 'test-session-proxy-token-value';

    setUp(() async {
      upstreamConnectCount = 0;
      upstreamSink = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      upstreamSink.listen((socket) {
        upstreamConnectCount++;
        socket.destroy();
      });

      httpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      proxy = LocalProxyServer(
        boundPort: httpServer.port,
        authToken: testToken,
        findProxy: (_) => 'PROXY 127.0.0.1:${upstreamSink.port}',
      );
      proxy.setCookieForTesting('B7Y9_2f85_auth', 'session-cookie-value');

      httpServer.listen((req) {
        unawaited(proxy.handleRequestSafely(req));
      });
    });

    tearDown(() async {
      await httpServer.close(force: true);
      await upstreamSink.close();
    });

    test(
      'rejects POST with untrusted Origin and makes zero upstream connections',
      () async {
        final resp = await _sendRawHttpRequest(
          port: httpServer.port,
          method: 'POST',
          path: '/2b/forum.php?mod=test_marker',
          headers: {
            'Host': 'localhost:${httpServer.port}',
            'Origin': 'https://untrusted.example',
            proxyAuthHeader: testToken,
          },
          body: 'message=test',
        );

        expect(resp.statusCode, 403);
        expect(upstreamConnectCount, 0);
      },
    );

    test(
      'rejects GET with non-localhost Host (DNS rebinding) and makes zero upstream connections',
      () async {
        final resp = await _sendRawHttpRequest(
          port: httpServer.port,
          method: 'GET',
          path: '/2b/api/mobile/index.php?version=4&module=profile',
          headers: {
            'Host': 'untrusted.example:${httpServer.port}',
            proxyAuthHeader: testToken,
          },
        );

        expect(resp.statusCode, 403);
        expect(upstreamConnectCount, 0);
      },
    );

    test(
      'rejects requests with Sec-Fetch-Site: cross-site and makes zero upstream connections',
      () async {
        final resp = await _sendRawHttpRequest(
          port: httpServer.port,
          method: 'GET',
          path: '/2b/api/mobile/index.php?version=4&module=profile',
          headers: {
            'Host': 'localhost:${httpServer.port}',
            'Sec-Fetch-Site': 'cross-site',
            proxyAuthHeader: testToken,
          },
        );

        expect(resp.statusCode, 403);
        expect(upstreamConnectCount, 0);
      },
    );

    test(
      'rejects /proxy/session/clear with untrusted Host without clearing cookies',
      () async {
        final resp = await _sendRawHttpRequest(
          port: httpServer.port,
          method: 'POST',
          path: '/proxy/session/clear',
          headers: {
            'Host': 'untrusted.example:${httpServer.port}',
          },
        );

        expect(resp.statusCode, 403);
        expect(proxy.cookieCount, 1);
        expect(proxy.hasCookie('B7Y9_2f85_auth'), isTrue);
      },
    );

    test(
      'rejects /proxy/session/clear with untrusted Origin without clearing cookies',
      () async {
        final resp = await _sendRawHttpRequest(
          port: httpServer.port,
          method: 'POST',
          path: '/proxy/session/clear',
          headers: {
            'Host': 'localhost:${httpServer.port}',
            'Origin': 'https://untrusted.example',
            proxyAuthHeader: testToken,
          },
        );

        expect(resp.statusCode, 403);
        expect(proxy.cookieCount, 1);
      },
    );

    test(
      'rejects /proxy/session/clear with missing or wrong token without clearing cookies',
      () async {
        final missingTokenResp = await _sendRawHttpRequest(
          port: httpServer.port,
          method: 'POST',
          path: '/proxy/session/clear',
          headers: {
            'Host': 'localhost:${httpServer.port}',
            'Origin': 'http://localhost:8080',
          },
        );
        expect(missingTokenResp.statusCode, 403);
        expect(proxy.cookieCount, 1);

        final wrongTokenResp = await _sendRawHttpRequest(
          port: httpServer.port,
          method: 'POST',
          path: '/proxy/session/clear',
          headers: {
            'Host': 'localhost:${httpServer.port}',
            'Origin': 'http://localhost:8080',
            proxyAuthHeader: 'wrong-token',
          },
        );
        expect(wrongTokenResp.statusCode, 403);
        expect(proxy.cookieCount, 1);
      },
    );

    test(
      'allows /proxy/session/clear with valid Host, localhost Origin, and token',
      () async {
        final resp = await _sendRawHttpRequest(
          port: httpServer.port,
          method: 'POST',
          path: '/proxy/session/clear',
          headers: {
            'Host': 'localhost:${httpServer.port}',
            'Origin': 'http://localhost:8080',
            proxyAuthHeader: testToken,
          },
        );

        expect(resp.statusCode, 204);
        expect(
          resp.headers['access-control-allow-origin'],
          'http://localhost:8080',
        );
        expect(
          resp.headers['access-control-expose-headers'],
          contains('X-S1-Locate-Page'),
        );
        expect(proxy.cookieCount, 0);
      },
    );

    test(
      'allows OPTIONS preflight for localhost Origin and preserves CORS headers',
      () async {
        final resp = await _sendRawHttpRequest(
          port: httpServer.port,
          method: 'OPTIONS',
          path: '/2b/api/mobile/index.php',
          headers: {
            'Host': 'localhost:${httpServer.port}',
            'Origin': 'http://localhost:8080',
          },
        );

        expect(resp.statusCode, 204);
        expect(
          resp.headers['access-control-allow-origin'],
          'http://localhost:8080',
        );
        expect(
          resp.headers['access-control-allow-headers'],
          contains(proxyAuthHeader),
        );
        expect(
          resp.headers['access-control-expose-headers'],
          allOf(contains('Location'), contains('X-S1-Locate-Page')),
        );
      },
    );

    test('rejects OPTIONS preflight with untrusted Host or Origin', () async {
      final badHost = await _sendRawHttpRequest(
        port: httpServer.port,
        method: 'OPTIONS',
        path: '/2b/api/mobile/index.php',
        headers: {
          'Host': 'untrusted.example:${httpServer.port}',
          'Origin': 'http://localhost:8080',
        },
      );
      expect(badHost.statusCode, 403);

      final badOrigin = await _sendRawHttpRequest(
        port: httpServer.port,
        method: 'OPTIONS',
        path: '/2b/api/mobile/index.php',
        headers: {
          'Host': 'localhost:${httpServer.port}',
          'Origin': 'https://untrusted.example',
        },
      );
      expect(badOrigin.statusCode, 403);
    });

    test('enforces auth token by default when no explicit token is provided',
        () async {
      final defaultServer = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final defaultProxy = LocalProxyServer(
        boundPort: defaultServer.port,
        findProxy: (_) => 'PROXY 127.0.0.1:${upstreamSink.port}',
      );
      defaultServer.listen((req) {
        unawaited(defaultProxy.handleRequestSafely(req));
      });
      addTearDown(() => defaultServer.close(force: true));

      final resp = await _sendRawHttpRequest(
        port: defaultServer.port,
        method: 'POST',
        path: '/proxy/session/clear',
        headers: {
          'Host': 'localhost:${defaultServer.port}',
          'Origin': 'http://localhost:8080',
        },
      );

      expect(resp.statusCode, 403);
      expect(upstreamConnectCount, 0);
    });
  });
}
