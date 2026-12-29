import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import '../lib/config/api_config.dart';
import '../lib/config/env_config.dart';
import '../lib/config/resource_domains.dart';

const String mobileUserAgent =
    'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) '
    'AppleWebKit/605.1.15 (KHTML, like Gecko) '
    'Version/17.0 Mobile/15E148 Safari/604.1';

/// 是否显式允许无 token 的本地开发模式（默认 false，须通过
/// `--define=PROXY_ALLOW_INSECURE_NO_AUTH=true` 显式开启）
const bool proxyAllowInsecureNoAuth = bool.fromEnvironment(
  'PROXY_ALLOW_INSECURE_NO_AUTH',
  defaultValue: false,
);

/// 允许的 CORS Origin（仅 localhost）
final _localhostOrigin = RegExp(r'^http://localhost(:\d+)?$');

/// 校验 Host 头是否精确匹配本地环回主机与绑定端口。
bool isAllowedHost(String? host, {int? port}) {
  if (host == null) return false;
  final normalized = host.trim().toLowerCase();
  if (normalized.isEmpty) return false;
  final expectedPort = port ?? ResourceDomains.proxyPort;
  return normalized == 'localhost:$expectedPort' ||
      normalized == '127.0.0.1:$expectedPort' ||
      normalized == '[::1]:$expectedPort';
}

/// 校验 Origin 头（缺失或匹配 http://localhost[:port] 时返回 true）。
bool isAllowedOrigin(String? origin) {
  if (origin == null) return true;
  return _localhostOrigin.hasMatch(origin.trim());
}

/// 判断 Sec-Fetch-Site 头是否为跨站请求。
bool isCrossSiteFetch(String? secFetchSite) {
  if (secFetchSite == null) return false;
  return secFetchSite.trim().toLowerCase() == 'cross-site';
}

/// 常量时间字节比较，避免认证令牌的时序侧信道泄露。
bool constantTimeEquals(String a, String b) {
  final aBytes = utf8.encode(a);
  final bBytes = utf8.encode(b);
  var diff = aBytes.length ^ bBytes.length;
  for (var i = 0; i < bBytes.length; i++) {
    final aByte = i < aBytes.length ? aBytes[i] : 0;
    diff |= aByte ^ bBytes[i];
  }
  return diff == 0;
}

String _resolveAuthToken() {
  if (EnvConfig.proxyAuthToken.isNotEmpty) {
    return EnvConfig.proxyAuthToken;
  }
  final random = Random.secure();
  final bytes = List<int>.generate(32, (_) => random.nextInt(256));
  return base64Url.encode(bytes);
}

void main() async {
  final port = ResourceDomains.proxyPort;
  final server = await HttpServer.bind('localhost', port);
  final allowInsecureNoAuth =
      proxyAllowInsecureNoAuth && EnvConfig.proxyAuthToken.isEmpty;
  final proxy = LocalProxyServer(
    boundPort: server.port,
    authToken: _resolveAuthToken(),
    allowInsecureNoAuth: allowInsecureNoAuth,
  );
  print('Proxy on http://localhost:${server.port}');
  if (EnvConfig.proxyAuthToken.isNotEmpty) {
    print('Auth token: ENABLED (from PROXY_AUTH_TOKEN)');
  } else if (allowInsecureNoAuth) {
    print('Auth token: DISABLED (PROXY_ALLOW_INSECURE_NO_AUTH=true)');
  } else {
    print(
      'Auth token: ENABLED (ephemeral random token; pass '
      '--define=PROXY_AUTH_TOKEN=<token> to share with Flutter Web)',
    );
  }

  await for (final req in server) {
    unawaited(proxy.handleRequestSafely(req));
  }
}

class LocalProxyServer {
  LocalProxyServer({
    int? boundPort,
    String? authToken,
    this.allowInsecureNoAuth = false,
    String Function(Uri uri)? findProxy,
  })  : boundPort = boundPort ?? ResourceDomains.proxyPort,
        _authToken = (authToken != null && authToken.isNotEmpty)
            ? authToken
            : _resolveAuthToken(),
        _findProxyFn = findProxy ?? _findProxy;

  final int boundPort;
  final String _authToken;
  final bool allowInsecureNoAuth;
  final String Function(Uri uri) _findProxyFn;

  /// 代理服务器端 Cookie 罐
  /// 登录时自动存储 S1 Cookie，图片请求时自动附加
  final Map<String, String> _cookieJar = {};

  /// img-proxy 404 缓存（避免对无头像用户重复请求）
  final Set<String> _imgProxy404Cache = {};

  int get cookieCount => _cookieJar.length;

  bool hasCookie(String name) => _cookieJar.containsKey(name);

  void setCookieForTesting(String name, String value) {
    _cookieJar[name] = value;
  }

  Future<void> handleRequestSafely(HttpRequest req) async {
    try {
      await _handleRequest(req);
    } catch (e, st) {
      print('ERROR: $e\n$st');
      try {
        _applyCors(req, req.response);
        req.response.statusCode = e is TimeoutException ? 504 : 502;
        req.response.write('Proxy error: $e');
        await req.response.close();
      } catch (_) {}
    }
  }

  bool _passesRequestGuard(HttpRequest req) {
    final hostValues = req.headers[HttpHeaders.hostHeader];
    if (hostValues == null ||
        hostValues.length != 1 ||
        !isAllowedHost(hostValues.first, port: boundPort)) {
      return false;
    }

    final fetchSiteValues = req.headers['sec-fetch-site'];
    if (fetchSiteValues != null && fetchSiteValues.any(isCrossSiteFetch)) {
      return false;
    }

    final originValues = req.headers['origin'];
    if (originValues != null && originValues.isNotEmpty) {
      if (originValues.length != 1 || !isAllowedOrigin(originValues.first)) {
        return false;
      }
    }

    return true;
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final res = req.response;

    // 共享请求守卫：在任何路由（含 OPTIONS、/proxy/session/clear 与上游转发）之前
    // 校验 Host、Sec-Fetch-Site 与 Origin，阻断 DNS 重绑定与跨站请求。
    if (!_passesRequestGuard(req)) {
      res.statusCode = 403;
      res.write('Forbidden');
      await res.close();
      return;
    }

    if (req.method == 'OPTIONS') {
      if (!_applyCors(req, res)) {
        res.statusCode = 403;
        await res.close();
        return;
      }
      res.statusCode = 204;
      await res.close();
      return;
    }

    if (!_verifyAuthToken(req)) {
      _applyCors(req, res);
      res.statusCode = 403;
      res.write('Invalid proxy token');
      await res.close();
      return;
    }

    // 清除代理端会话：已通过 Host / Origin / Sec-Fetch-Site / Token 校验。
    if (req.method == 'POST' && req.uri.path == '/proxy/session/clear') {
      _cookieJar.clear();
      _imgProxy404Cache.clear();
      if (!_applyCors(req, res)) {
        res.statusCode = 403;
        await res.close();
        return;
      }
      res.statusCode = 204;
      await res.close();
      print('Session cleared');
      return;
    }

    final isImgProxy = req.uri.path.startsWith('/img-proxy');
    // Web 端外链图床上传（浏览器无法直连 p.sda1.dev，CORS）
    final isExtUpload = req.uri.path == '/ext-upload';

    Uri target;
    ResourceType? imgResourceType;
    if (isExtUpload) {
      if (req.method != 'POST') {
        _applyCors(req, res);
        res.statusCode = 405;
        res.write('Method not allowed');
        await res.close();
        return;
      }
      final filename = req.uri.queryParameters['filename'] ?? 'image.jpg';
      target = Uri.parse(
        '${ResourceDomains.externalImageUploadUrl}'
        '?filename=${Uri.encodeQueryComponent(filename)}',
      );
    } else if (isImgProxy) {
      final targetUrl = req.uri.queryParameters['url'];
      if (targetUrl == null) {
        _applyCors(req, res);
        res.statusCode = 400;
        await res.close();
        return;
      }
      if (_imgProxy404Cache.contains(targetUrl)) {
        _applyCors(req, res);
        res.statusCode = 404;
        await res.close();
        return;
      }
      target = Uri.parse(targetUrl);
      if (!ResourceDomains.isAllowedImgProxyTarget(target)) {
        _applyCors(req, res);
        res.statusCode = 403;
        res.write('Target URL not allowed');
        await res.close();
        return;
      }
      imgResourceType = ResourceDomains.match(target.host)?.type;
    } else {
      var path = req.uri.path;
      final query = req.uri.query;
      if (!path.startsWith('/2b/')) path = '/2b$path';
      target = Uri.parse(
        'https://${ResourceDomains.apiHost}$path${query.isNotEmpty ? '?$query' : ''}',
      );
    }

    final client = HttpClient()
      ..connectionTimeout = const Duration(
        seconds: EnvConfig.connectTimeoutSeconds,
      )
      ..findProxy = _findProxyFn;
    final upReq = await client.openUrl(req.method, target);
    // 禁止自动跟随重定向，避免绕过 allowlist；findpost 等依赖显式 Location。
    upReq.followRedirects = false;

    if (isImgProxy) {
      upReq.headers.set('Host', target.host);
      upReq.headers.set('Referer', ResourceDomains.getReferer(target.host));
      upReq.headers.set('User-Agent', mobileUserAgent);
      upReq.headers.set('Accept', 'image/*,*/*;q=0.8');
      if (imgResourceType == ResourceType.authImage) {
        _attachCookies(upReq);
      }
    } else if (isExtUpload) {
      final ct = req.headers.contentType;
      if (ct != null) upReq.headers.set('Content-Type', ct.toString());
      upReq.headers.set('Host', target.host);
      upReq.headers.set('User-Agent', mobileUserAgent);
      upReq.headers.set('Accept', 'application/json,*/*;q=0.8');
    } else {
      final ct = req.headers.contentType;
      if (ct != null) upReq.headers.set('Content-Type', ct.toString());
      upReq.headers.set('User-Agent', mobileUserAgent);
      final isForumAttachUpload = target.path.contains('misc.php') &&
          target.queryParameters['operation'] == 'upload';
      if (isForumAttachUpload) {
        final clientReferer = req.headers.value('referer');
        final clientOrigin = req.headers.value('origin');
        upReq.headers.set(
          'Referer',
          (clientReferer != null && clientReferer.isNotEmpty)
              ? clientReferer
              : _resolveReferer(target),
        );
        if (clientOrigin != null && clientOrigin.isNotEmpty) {
          upReq.headers.set('Origin', clientOrigin);
        }
        upReq.headers.set('Accept', '*/*');
      } else {
        upReq.headers.set('Referer', _resolveReferer(target));
      }
      if (target.path.contains('forum.php') &&
          target.queryParameters['inajax'] == '1') {
        upReq.headers.set('X-Requested-With', 'XMLHttpRequest');
      }
      _attachCookies(upReq);
    }

    final body = await req.fold<List<int>>([], (a, b) => a..addAll(b));
    if (body.isNotEmpty) {
      upReq.bufferOutput = true;
      upReq.headers.set('Content-Length', body.length.toString());
      upReq.add(body);
    }

    // 图床 / 论坛附件上传需更长超时：Web 先收齐字节再转发，大图易超过 API 默认 30s。
    final isForumAttachUpload = target.path.contains('misc.php') &&
        target.queryParameters['operation'] == 'upload';
    final upstreamTimeoutSeconds = (isExtUpload || isForumAttachUpload)
        ? EnvConfig.imageUploadTimeoutSeconds
        : EnvConfig.receiveTimeoutSeconds;

    print('>>> ${req.method} $target');
    final upRes = await upReq.close().timeout(
      Duration(seconds: upstreamTimeoutSeconds),
      onTimeout: () {
        client.close(force: true);
        throw TimeoutException('Upstream response timed out: $target');
      },
    );
    print('<<< ${upRes.statusCode}');

    _storeCookies(upRes.headers['set-cookie']);

    final bytes =
        await upRes.fold<List<int>>([], (a, b) => a..addAll(b)).timeout(
      Duration(seconds: upstreamTimeoutSeconds),
      onTimeout: () {
        client.close(force: true);
        throw TimeoutException('Upstream body timed out: $target');
      },
    );
    client.close(force: true);

    if (isImgProxy && upRes.statusCode == 404) {
      _imgProxy404Cache.add(req.uri.queryParameters['url']!);
      print('  404 cached: ${req.uri.queryParameters['url']}');
    }

    // findpost：浏览器跨域 + followRedirects=false 时 301 常变成 opaque，JS 读不到 Location。
    // 代理直接解析页码并以 200 + X-S1-Locate-Page 返回，避免 Web 定位失败。
    final isFindpost = target.queryParameters['goto'] == 'findpost';
    final upstreamLocation = upRes.headers.value(HttpHeaders.locationHeader);
    if (isFindpost &&
        upRes.statusCode >= 300 &&
        upRes.statusCode < 400 &&
        upstreamLocation != null) {
      final page = _locatePageFromRedirect(
        upstreamLocation,
        expectedTid: target.queryParameters['ptid'],
      );
      res.statusCode = 200;
      _applyCors(req, res);
      _forwardCookies(res, upRes.headers['set-cookie']);
      res.headers.set('content-type', 'application/json; charset=utf-8');
      res.headers.set('X-S1-Locate-Page', '$page');
      res.write('{"page":$page}');
      await res.close();
      return;
    }

    res.statusCode = upRes.statusCode;
    _applyCors(req, res);
    _forwardCookies(res, upRes.headers['set-cookie']);
    final redirectLocation = rewriteProxyLocation(
      upstreamLocation,
      target,
    );
    if (redirectLocation != null) {
      res.headers.set(HttpHeaders.locationHeader, redirectLocation);
    }

    res.add(bytes);
    await res.close();
  }

  bool _verifyAuthToken(HttpRequest req) {
    if (allowInsecureNoAuth) return true;
    final tokenValues = req.headers[proxyAuthHeader];
    if (tokenValues == null || tokenValues.length != 1) return false;
    return constantTimeEquals(tokenValues.first, _authToken);
  }

  bool _applyCors(HttpRequest req, HttpResponse res) {
    final origin = req.headers.value('Origin');
    if (origin != null && _localhostOrigin.hasMatch(origin)) {
      res.headers.set('Access-Control-Allow-Origin', origin);
      res.headers.set(
        'Access-Control-Allow-Methods',
        'GET, POST, PUT, DELETE, OPTIONS',
      );
      res.headers.set(
        'Access-Control-Allow-Headers',
        'Content-Type, Content-Length, Cookie, X-Requested-With, $proxyAuthHeader',
      );
      res.headers.set('Access-Control-Allow-Credentials', 'true');
      // Location：原生可读；X-S1-Locate-Page：findpost 由代理改写为 200 时携带页码。
      res.headers.set(
        'Access-Control-Expose-Headers',
        'Location, location, X-S1-Locate-Page, x-s1-locate-page',
      );
      return true;
    }
    if (origin == null) {
      // 非浏览器直连（如 curl）无需 CORS
      return true;
    }
    return false;
  }

  void _attachCookies(HttpClientRequest req) {
    final matched = <String>[];
    for (final entry in _cookieJar.entries) {
      if (entry.key.startsWith(ResourceDomains.cookiePrefix)) {
        matched.add('${entry.key}=${entry.value}');
      }
    }
    if (matched.isNotEmpty) {
      req.headers.set('Cookie', matched.join('; '));
      print('  Cookies attached: ${matched.length}');
    }
  }

  void _storeCookies(List<String>? setCookieHeaders) {
    if (setCookieHeaders == null) return;
    for (final header in setCookieHeaders) {
      final parts = header.split(';');
      if (parts.isEmpty) continue;
      final nameValue = parts[0].trim();
      final eqIdx = nameValue.indexOf('=');
      if (eqIdx == -1) continue;
      final name = nameValue.substring(0, eqIdx).trim();
      final value = nameValue.substring(eqIdx + 1).trim();
      _cookieJar[name] = value;
      print('  Cookie stored: $name');
    }
  }

  void _forwardCookies(HttpResponse res, List<String>? setCookieHeaders) {
    if (setCookieHeaders == null) return;
    for (final v in setCookieHeaders) {
      final parts = v.split(';');
      final cleanedParts = parts.where((part) {
        final trimmed = part.trim().toLowerCase();
        return !trimmed.startsWith('domain=') && trimmed != 'secure';
      }).toList();
      res.headers.add('set-cookie', cleanedParts.join('; '));
    }
  }
}

/// Discuz findpost Location → 页码（page=0 / 缺省 → 1）。
int _locatePageFromRedirect(String location, {String? expectedTid}) {
  final redirected = upstreamRequestResolve(location);
  final fromQuery = int.tryParse(redirected.queryParameters['page'] ?? '');
  if (fromQuery != null) return fromQuery < 1 ? 1 : fromQuery;
  final pathMatch =
      RegExp(r'thread-\d+-(\d+)-\d+\.html').firstMatch(redirected.path);
  if (pathMatch != null) {
    final p = int.tryParse(pathMatch.group(1) ?? '') ?? 1;
    return p < 1 ? 1 : p;
  }
  final tid = expectedTid;
  if (tid != null &&
      tid.isNotEmpty &&
      (redirected.queryParameters['tid'] == tid ||
          redirected.path.contains('thread-$tid-'))) {
    return 1;
  }
  return 1;
}

Uri upstreamRequestResolve(String location) {
  // Location 常为相对路径 forum.php?...
  return Uri.parse('https://stage1st.com/2b/').resolve(location.trim());
}

String _findProxy(Uri uri) {
  final proxy = Platform.environment['S1_UPSTREAM_PROXY'] ??
      Platform.environment['HTTPS_PROXY'] ??
      Platform.environment['https_proxy'] ??
      Platform.environment['HTTP_PROXY'] ??
      Platform.environment['http_proxy'] ??
      Platform.environment['ALL_PROXY'] ??
      Platform.environment['all_proxy'];
  if (proxy == null || proxy.isEmpty) return 'DIRECT';

  final parsed = Uri.tryParse(proxy);
  if (parsed == null || parsed.host.isEmpty) return 'DIRECT';
  final port = parsed.hasPort ? parsed.port : 7890;
  return 'PROXY ${parsed.host}:$port';
}

String _resolveReferer(Uri target) {
  if (target.path.contains('forum.php')) {
    final mod = target.queryParameters['mod'];
    final action = target.queryParameters['action'];
    if (mod == 'post' && action == 'reply') {
      final fid = target.queryParameters['fid'] ?? '';
      final tid = target.queryParameters['tid'] ?? '';
      final reppost = target.queryParameters['reppost'] ?? '0';
      if (fid.isNotEmpty && tid.isNotEmpty) {
        return ApiConfig.forumReplyReferer(
          fid: fid,
          tid: tid,
          reppost: reppost,
        );
      }
    }
  }
  return ResourceDomains.defaultReferer;
}

/// 将同源上游重定向改写回本地代理，避免浏览器绕过 CORS/Cookie 代理。
String? rewriteProxyLocation(String? location, Uri upstreamRequest) {
  if (location == null || location.trim().isEmpty) return null;
  final resolved = upstreamRequest.resolve(location.trim());
  if (resolved.host != upstreamRequest.host ||
      (resolved.scheme != 'http' && resolved.scheme != 'https')) {
    return null;
  }
  return Uri(
    scheme: 'http',
    host: 'localhost',
    port: ResourceDomains.proxyPort,
    path: resolved.path,
    query: resolved.hasQuery ? resolved.query : null,
    fragment: resolved.hasFragment ? resolved.fragment : null,
  ).toString();
}
