import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';
import 'package:cookie_jar/cookie_jar.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:path_provider/path_provider.dart';
import '../config/api_config.dart';
import '../config/constants.dart';
import '../config/env_config.dart';
import '../config/resource_domains.dart';
import 'formhash_service.dart';
import 'encrypted_cookie_storage.dart';
import 'talker.dart';
import '../models/app_exceptions.dart';
import 's1_http_event.dart';
import 'esa_verification_coordinator.dart';
import '../utils/server_notice.dart';
import '../utils/discuz_error_body.dart';
import '../utils/esa_challenge.dart';

class S1HttpClient {
  S1HttpClient(this._ref)
      : _testContainer = null,
        _now = DateTime.now,
        _delay = _defaultDelay,
        _jsonDecoder = jsonDecode;

  @visibleForTesting
  S1HttpClient.test(
    this._testContainer,
    Dio dio, {
    PersistCookieJar? cookieJar,
    bool attachInterceptors = false,
    DateTime Function()? now,
    Future<void> Function(Duration)? delay,
    Object? Function(String)? jsonDecoder,
  })  : _ref = null,
        _dio = dio,
        _cookieJar = cookieJar,
        _initialized = true,
        _now = now ?? DateTime.now,
        _delay = delay ?? _defaultDelay,
        _jsonDecoder = jsonDecoder ?? jsonDecode {
    if (attachInterceptors) {
      if (cookieJar != null) {
        _dio.interceptors.add(CookieManager(cookieJar));
      }
      _dio.interceptors.add(_buildInterceptorsWrapper());
    }
  }

  late Dio _dio;
  bool _initialized = false;
  PersistCookieJar? _cookieJar;
  final List<DateTime> _apiRequestTimestamps = [];
  final List<DateTime> _mediaRequestTimestamps = [];
  final Ref? _ref;
  final ProviderContainer? _testContainer;
  final DateTime Function() _now;
  final Future<void> Function(Duration) _delay;
  final Object? Function(String) _jsonDecoder;
  Future<void> _apiRateLimitQueue = Future.value();
  Future<void> _mediaRateLimitQueue = Future.value();

  /// 客户端观测到的事件（未读计数 / 服务器公告）。provider 层适配器订阅；
  /// 客户端自身不读写这些 provider（formhash 除外，它是请求协作状态）。
  final _events = StreamController<S1HttpEvent>.broadcast();
  Stream<S1HttpEvent> get events => _events.stream;

  static String get _proxyUrl => 'http://localhost:${EnvConfig.proxyPort}';
  static bool get _isWeb => kIsWeb;

  static Future<void> _defaultDelay(Duration duration) =>
      Future<void>.delayed(duration);

  PersistCookieJar get cookieJar => _cookieJar!;
  Dio get dio => _dio;
  bool get isInitialized => _initialized;

  Future<void> init() async {
    if (!_isWeb) {
      final appDocDir = await getApplicationDocumentsDirectory();
      final cookiePath = '${appDocDir.path}/.cookies/';
      final storage = await EncryptedCookieStorage.create(cookiePath);
      _cookieJar = PersistCookieJar(storage: storage);
    }

    final headers = <String, String>{
      'Accept':
          'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
    };
    if (!_isWeb) {
      headers['User-Agent'] = S1Constants.mobileUserAgent;
    }

    _dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(
          seconds: EnvConfig.connectTimeoutSeconds,
        ),
        receiveTimeout: const Duration(
          seconds: EnvConfig.receiveTimeoutSeconds,
        ),
        sendTimeout: const Duration(seconds: EnvConfig.sendTimeoutSeconds),
        headers: headers,
      ),
    );

    if (_isWeb) {
      _dio.options.extra['withCredentials'] = true;
    }

    if (!_isWeb) {
      _dio.interceptors.add(CookieManager(_cookieJar!));
    }

    _dio.interceptors.add(_buildInterceptorsWrapper());
    _initialized = true;
  }

  /// 将阿里云 ESA 人机验证颁发的通行 Cookie 合并保存到本地 CookieJar，
  /// 不清空现有登录态 Cookie；Web 端或未初始化 CookieJar 时安全 no-op。
  Future<void> mergeEsaCookies(List<Cookie> cookies) async {
    if (_isWeb) return;
    final jar = _cookieJar;
    if (jar == null) return;

    final esaCookies = EsaChallengeDetector.filterEsaCookies(cookies);
    if (esaCookies.isEmpty) return;

    final apiUri = Uri.parse('https://${ResourceDomains.apiHost}/');
    // 先将可能残留的同名 Domain Cookie 过期清除，避免与 Host-Only Cookie 并存导致
    // 请求头同时携带新旧两份 acw_sc__v3 / acw_tc。
    final expireDomainCookies = esaCookies
        .map(
          (cookie) => Cookie(cookie.name, '')
            ..domain = ResourceDomains.apiHost
            ..path = '/'
            ..maxAge = 0,
        )
        .toList(growable: false);
    await jar.saveFromResponse(apiUri, expireDomainCookies);

    // 统一按 Host-Only（domain = null）写入，与 ESA 服务端原生 Set-Cookie 保持一致。
    final normalized = esaCookies.map((cookie) {
      return Cookie(cookie.name, cookie.value)
        ..path =
            (cookie.path != null && cookie.path!.isNotEmpty) ? cookie.path : '/'
        ..expires = cookie.expires
        ..maxAge = cookie.maxAge
        ..httpOnly = cookie.httpOnly
        ..secure = cookie.secure;
    }).toList(growable: false);

    await jar.saveFromResponse(apiUri, normalized);
  }

  InterceptorsWrapper _buildInterceptorsWrapper() {
    return InterceptorsWrapper(
      onRequest: (options, handler) async {
        await _enforceRateLimit(isMedia: _isMediaRequest(options));

        if (options.extra['s1DesktopUa'] == true && !_isWeb) {
          options.headers['User-Agent'] = S1Constants.desktopUserAgent;
        }

        final skipFormhash = options.extra['s1SkipFormhash'] == true ||
            _isForumAttachmentUpload(options);
        final currentFormhash = _read(formhashProvider);
        if (!skipFormhash &&
            currentFormhash.isNotEmpty &&
            (options.method == 'POST' || options.method == 'PUT')) {
          if (!options.path.contains('formhash=')) {
            final separator = options.path.contains('?') ? '&' : '?';
            options.path =
                '${options.path}${separator}formhash=$currentFormhash';
          }

          if (options.data is Map) {
            final dataMap = options.data as Map;
            if (!dataMap.containsKey('formhash')) {
              dataMap['formhash'] = currentFormhash;
            }
          } else if (options.data is String) {
            final dataStr = options.data as String;
            if (!dataStr.contains('formhash=')) {
              options.data = dataStr.isEmpty
                  ? 'formhash=$currentFormhash'
                  : '$dataStr&formhash=$currentFormhash';
            }
          } else if (options.data is! FormData) {
            options.data ??= {'formhash': currentFormhash};
          }
        }

        _applyForumPostHeaders(options);
        // Native auth images: CookieManager 只按请求 host 匹配；若登录
        // Cookie 是 host-only（无 Domain=.stage1st.com），不会带到
        // img.stage1st.com。与 proxy_server _attachCookies 对齐，强制带上
        // API 会话 Cookie + Referer（CDN/源站防盗链）。
        await _applyAuthImageRequest(options);

        if (_isWeb) {
          final uri = Uri.parse(options.path);
          final rule = ResourceDomains.match(uri.host);

          if (!options.path.startsWith(_proxyUrl) &&
              rule != null &&
              ResourceDomains.requiresProxy(uri.host)) {
            if (rule.type == ResourceType.authImage) {
              options.path =
                  '$_proxyUrl/img-proxy?url=${Uri.encodeComponent(options.path)}';
            } else if (rule.type == ResourceType.api) {
              final path = uri.path;
              final queryParts = options.path.split('?');
              final rawQuery =
                  queryParts.length > 1 ? queryParts.sublist(1).join('?') : '';
              options.path =
                  '$_proxyUrl$path${rawQuery.isNotEmpty ? '?$rawQuery' : ''}';
            }
          } else if (!options.path.startsWith(_proxyUrl) &&
              options.method == 'GET' &&
              options.responseType == ResponseType.bytes &&
              ResourceDomains.isAllowedImgProxyTarget(uri)) {
            options.path =
                '$_proxyUrl/img-proxy?url=${Uri.encodeComponent(options.path)}';
          }

          // 代理请求注入访问令牌
          if (options.path.startsWith(_proxyUrl) &&
              EnvConfig.proxyAuthToken.isNotEmpty) {
            options.headers[proxyAuthHeader] = EnvConfig.proxyAuthToken;
          }
        }

        handler.next(options);
      },
      onResponse: (response, handler) async {
        if (!_isMediaRequest(response.requestOptions) &&
            EsaChallengeDetector.isChallengeResponse(response)) {
          await _handleEsaChallenge(
            options: response.requestOptions,
            response: response,
            onResolve: handler.resolve,
            onReject: handler.reject,
          );
          return;
        }
        final inspectedData = _decodeJsonObjectResponseOnce(response);
        if (inspectedData != null) {
          final formhash = FormhashExtractor.fromApiResponse(inspectedData);
          if (formhash != null) {
            _read(formhashProvider.notifier).update(formhash);
          }
          _extractAndUpdateNotice(inspectedData);
          _offerServerNotice(ServerNotice.fromResponseBody(inspectedData));
        }
        handler.next(response);
      },
      onError: (error, handler) async {
        _logRejectedResponse(error);
        if (!_isMediaRequest(error.requestOptions) &&
            EsaChallengeDetector.isChallengeError(error)) {
          await _handleEsaChallenge(
            options: error.requestOptions,
            response: error.response,
            onResolve: handler.resolve,
            onReject: handler.reject,
            originalError: error,
          );
          return;
        }
        // 错误体里可能携带着官方公告（维护页 / 网关错误页 / 5xx JSON）：
        // 抽得出原文才升级提示，抽不出则维持原错误与通用文案。
        final notice = ServerNotice.fromErrorBody(error.response?.data);
        if (notice != null) {
          _offerServerNotice(notice);
          handler.next(
            DioException(
              requestOptions: error.requestOptions,
              response: error.response,
              type: error.type,
              // 保留原 message / stackTrace，包装只替换 error 语义，
              // 不丢可观测性（底层 cause 信息）。
              message: error.message,
              stackTrace: error.stackTrace,
              error: ServerMaintenanceException(notice),
            ),
          );
          return;
        }
        // 无公告可提取的 5xx：把响应体压成一句原因带进错误语义，别让
        // 「服务器暂时不可用」吞掉 Discuz 的 System Error / 安全校验原文。
        final status = error.response?.statusCode;
        if (status != null && status >= 500) {
          final body = _responseBodyText(error.response?.data);
          handler.next(
            DioException(
              requestOptions: error.requestOptions,
              response: error.response,
              type: error.type,
              message: error.message,
              stackTrace: error.stackTrace,
              error: ServerBusyException(
                statusCode: status,
                detail: summarizeErrorBody(body),
                securityRejected: looksLikeDiscuzSecurityReject(body),
              ),
            ),
          );
          return;
        }
        handler.next(error);
      },
    );
  }

  Future<void> _handleEsaChallenge({
    required RequestOptions options,
    required Response<dynamic>? response,
    required void Function(Response<dynamic>) onResolve,
    required void Function(DioException) onReject,
    DioException? originalError,
  }) async {
    final targetUri = _requestUri(options);
    final alreadyRetried = options.extra['s1EsaRetried'] == true;
    final isSilent = options.extra['s1Silent'] == true;
    final canAutoRetry =
        !alreadyRetried && !isSilent && options.method.toUpperCase() == 'GET';

    if (canAutoRetry) {
      final verified = await _read(esaVerificationCoordinatorProvider)
          .requestVerification(targetUri: targetUri);
      if (verified) {
        final retryExtra = Map<String, dynamic>.from(options.extra)
          ..['s1EsaRetried'] = true;
        final retryHeaders = Map<String, dynamic>.from(options.headers)
          ..remove('cookie')
          ..remove('Cookie');
        final retryOptions = options.copyWith(
          headers: retryHeaders,
          extra: retryExtra,
        );
        try {
          final retried = await _dio.fetch<dynamic>(retryOptions);
          onResolve(retried);
        } on DioException catch (retryError) {
          onReject(retryError);
        }
        return;
      }
    }

    onReject(
      DioException(
        requestOptions: options,
        response: response,
        type: originalError?.type ?? DioExceptionType.badResponse,
        message: originalError?.message,
        stackTrace: originalError?.stackTrace,
        error: HumanVerificationRequiredException(requestUri: targetUri),
      ),
    );
  }

  static bool _isMediaRequest(RequestOptions options) {
    if (options.responseType == ResponseType.bytes) return true;
    final flag = options.extra['s1Media'];
    return flag == true;
  }

  /// Discuz `misc.php?mod=swfupload` 不走 formhash；勿往 multipart 旁路塞字段。
  static bool _isForumAttachmentUpload(RequestOptions options) {
    final uri = _requestUri(options);
    return uri.path.contains('misc.php') &&
        uri.queryParameters['mod'] == 'swfupload' &&
        uri.queryParameters['operation'] == 'upload';
  }

  Future<void> _enforceRateLimit({bool isMedia = false}) async {
    final previous = isMedia ? _mediaRateLimitQueue : _apiRateLimitQueue;
    final gate = Completer<void>();
    if (isMedia) {
      _mediaRateLimitQueue = gate.future;
    } else {
      _apiRateLimitQueue = gate.future;
    }
    await previous;

    final timestamps =
        isMedia ? _mediaRequestTimestamps : _apiRequestTimestamps;
    final maxPerSecond = isMedia
        ? S1Constants.maxMediaRequestsPerSecond
        : S1Constants.maxRequestsPerSecond;

    try {
      while (true) {
        final now = _now();
        timestamps.removeWhere(
          (timestamp) =>
              now.difference(timestamp) >= const Duration(seconds: 1),
        );
        if (timestamps.length < maxPerSecond) {
          timestamps.add(_now());
          return;
        }

        final oldest = timestamps.first;
        final waitTime = const Duration(seconds: 1) - now.difference(oldest);
        if (waitTime.isNegative || waitTime == Duration.zero) {
          continue;
        }
        await _delay(waitTime);
      }
    } finally {
      gate.complete();
    }
  }

  @visibleForTesting
  Future<void> debugEnforceRateLimit({bool isMedia = false}) =>
      _enforceRateLimit(isMedia: isMedia);

  Future<Response> get(
    String url, {
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) {
    return _dio.get(url, queryParameters: queryParameters, options: options);
  }

  Future<Response> post(String url, {dynamic data, Options? options}) {
    return _dio.post(url, data: data, options: options);
  }

  void updateFormhash(String formhash) {
    if (formhash.isEmpty) return;
    _read(formhashProvider.notifier).update(formhash);
  }

  /// 当前缓存的 formhash；空字符串表示尚未取得。
  String get currentFormhash => _read(formhashProvider);

  /// 缓存任意 Mobile API 响应中的 formhash。
  ///
  /// 新主题预检本身就是权限与表单来源，不能再退回到可能不匹配的
  /// forumindex/viewthread 响应。
  void cacheFormhashFromResponse(dynamic data) {
    _cacheFormhash(data);
  }

  /// 发帖前确保 formhash 已从 Mobile API 或回复页 HTML 中缓存。
  ///
  /// [force] 为 true 时丢弃缓存并重新拉取（回复 POST 前必须使用，避免登录等
  /// 操作消耗掉旧的 formhash）。
  Future<bool> ensureFormhash({
    String? tid,
    String? fid,
    bool force = false,
  }) async {
    if (force) {
      _read(formhashProvider.notifier).clear();
    } else if (_read(formhashProvider).isNotEmpty) {
      return true;
    }

    if (tid != null && tid.isNotEmpty) {
      await _fetchFormhashFromMobileApi(
        '${ApiConfig.mobileApiUrl}'
        '?module=${ApiConfig.moduleViewThread}&version=4&tid=$tid',
      );
    }
    if (_read(formhashProvider).isNotEmpty) return true;

    await _fetchFormhashFromMobileApi(
      '${ApiConfig.mobileApiUrl}'
      '?module=${ApiConfig.moduleForumIndex}&version=4',
    );
    if (_read(formhashProvider).isNotEmpty) return true;

    await _fetchFormhashFromMobileApi(
      '${ApiConfig.mobileApiUrl}?module=${ApiConfig.moduleLogin}&version=4',
    );
    if (_read(formhashProvider).isNotEmpty) return true;

    if (fid != null && fid.isNotEmpty && tid != null && tid.isNotEmpty) {
      await _fetchFormhashFromReplyPage(fid: fid, tid: tid);
    }
    return _read(formhashProvider).isNotEmpty;
  }

  /// 确保 formhash 可用并返回 token；失败时返回 `null`。
  ///
  /// 供需要显式把 formhash 放入 GET query 的场景（每日签到），不改变
  /// 现有 POST/PUT 自动注入行为。
  Future<String?> requireFormhash({bool force = false}) async {
    final ok = await ensureFormhash(force: force);
    if (!ok) return null;
    final token = currentFormhash;
    return token.isEmpty ? null : token;
  }

  /// 登录/登出后刷新 formhash，避免沿用已消耗的验证串。
  Future<void> refreshFormhashAfterAuth() async {
    _read(formhashProvider.notifier).clear();
    await _fetchFormhashFromMobileApi(
      '${ApiConfig.mobileApiUrl}?module=${ApiConfig.moduleLogin}&version=4',
    );
    if (_read(formhashProvider).isNotEmpty) return;

    await _fetchFormhashFromMobileApi(
      '${ApiConfig.mobileApiUrl}'
      '?module=${ApiConfig.moduleForumIndex}&version=4',
    );
  }

  Future<void> _fetchFormhashFromMobileApi(String url) async {
    try {
      final response = await get(url);
      _cacheFormhash(response.data);
    } catch (e, st) {
      talker.handle(e, st, 'Fetch formhash from mobile API failed');
    }
  }

  Future<void> _fetchFormhashFromReplyPage({
    required String fid,
    required String tid,
  }) async {
    try {
      final url = ApiConfig.forumReplyReferer(fid: fid, tid: tid);
      final response = await get(url);
      final html = response.data?.toString() ?? '';
      final formhash = FormhashExtractor.fromHtml(html);
      if (formhash != null) {
        _read(formhashProvider.notifier).update(formhash);
      }
    } catch (e, st) {
      talker.handle(e, st, 'Fetch formhash from reply page failed');
    }
  }

  /// 将 JSON 对象字符串响应体在拦截器内最多解码一次。
  ///
  /// 非 [ResponseType.plain] 请求会把解码后的 `Map<String, dynamic>` 回写到
  /// `response.data`，避免下游 `ApiService.ensureJson` 再次 `jsonDecode`。
  /// HTML、非 JSON 字符串与非法 JSON 均保持 `response.data` 原样；其中以 `{`
  /// 开头却触发 [FormatException] 的响应体返回 `null`，避免后续辅助函数重复
  /// 解码报错。
  dynamic _decodeJsonObjectResponseOnce(Response<dynamic> response) {
    final data = response.data;
    if (data is! String) return data;
    if (!data.trimLeft().startsWith('{')) return data;
    try {
      final decoded = _jsonDecoder(data);
      if (decoded is Map<String, dynamic>) {
        if (response.requestOptions.responseType != ResponseType.plain) {
          response.data = decoded;
        }
        return decoded;
      }
      return data;
    } on FormatException {
      return null;
    }
  }

  void _cacheFormhash(dynamic data) {
    final formhash = FormhashExtractor.fromApiResponse(data);
    if (formhash != null) {
      _read(formhashProvider.notifier).update(formhash);
    }
  }

  void _extractAndUpdateNotice(dynamic data) {
    final event = unreadNoticeFromResponse(data);
    if (event != null) _events.add(event);
  }

  /// 从响应体中派生未读计数事件；形状不符返回 `null`。
  ///
  /// 纯函数，供测试直接验证派生逻辑（拦截器只负责调用与转发）。
  static S1UnreadNoticeEvent? unreadNoticeFromResponse(dynamic data) {
    try {
      Map<String, dynamic>? jsonMap;
      if (data is Map) {
        jsonMap = Map<String, dynamic>.from(data);
      } else if (data is String) {
        final trimmed = data.trimLeft();
        if (trimmed.startsWith('{')) {
          jsonMap = jsonDecode(data) as Map<String, dynamic>?;
        }
      }

      if (jsonMap != null) {
        final variables = jsonMap['Variables'];
        if (variables is Map && variables.containsKey('notice')) {
          final noticeMap = variables['notice'];
          if (noticeMap is Map) {
            return S1UnreadNoticeEvent(Map<String, dynamic>.from(noticeMap));
          }
        }
      }
    } catch (e, st) {
      talker.handle(e, st, 'unreadNoticeFromResponse: ignore malformed body');
    }
    return null;
  }

  /// 转发服务器官方公告原文（会话级提示）；由适配器落到 [serverNoticeProvider]。
  void _offerServerNotice(String? notice) {
    if (notice == null) return;
    _events.add(S1ServerNoticeEvent(notice));
  }

  T _read<T>(ProviderListenable<T> provider) {
    final ref = _ref;
    if (ref != null) return ref.read(provider);
    return _testContainer!.read(provider);
  }

  static void _applyForumPostHeaders(RequestOptions options) {
    if (options.method != 'POST') return;

    final uri = _requestUri(options);
    if (!uri.path.contains('forum.php')) return;
    if (uri.queryParameters['mod'] != 'post') return;

    final action = uri.queryParameters['action'];
    if (!_isWeb) {
      final existingReferer =
          options.headers['Referer'] ?? options.headers['referer'];
      final hasReferer =
          existingReferer is String && existingReferer.isNotEmpty;
      if (!hasReferer) {
        if (action == 'reply') {
          final fid = uri.queryParameters['fid'] ?? '';
          final tid = uri.queryParameters['tid'] ?? '';
          final reppost = uri.queryParameters['reppost'] ?? '0';
          if (fid.isNotEmpty && tid.isNotEmpty) {
            options.headers['Referer'] = ApiConfig.forumReplyReferer(
              fid: fid,
              tid: tid,
              reppost: reppost,
            );
          }
        } else {
          options.headers['Referer'] = ResourceDomains.defaultReferer;
        }
      }
    }
    options.headers['X-Requested-With'] = 'XMLHttpRequest';
  }

  /// Native `img.stage1st.com` 等认证图：补 Referer / Accept，并用 API 域会话 Cookie。
  ///
  /// Web 走 `/img-proxy`，由 [scripts/proxy_server.dart] 注入同等头，此处跳过。
  Future<void> _applyAuthImageRequest(RequestOptions options) async {
    if (_isWeb) return;

    final uri = _requestUri(options);
    if (ResourceDomains.match(uri.host)?.type != ResourceType.authImage) {
      return;
    }

    applyAuthImageHeaders(options);

    final jar = _cookieJar;
    if (jar == null) return;

    final cookies = await jar.loadForRequest(
      Uri.parse('https://${ResourceDomains.apiHost}/2b/'),
    );
    applyAuthImageSessionCookies(options, cookies);
  }

  /// 设置认证图请求的 Referer / Accept（与代理 `/img-proxy` 一致）。
  @visibleForTesting
  static void applyAuthImageHeaders(RequestOptions options) {
    final existingReferer =
        options.headers['Referer'] ?? options.headers['referer'];
    if (existingReferer is! String || existingReferer.isEmpty) {
      final host = _requestUri(options).host;
      options.headers['Referer'] = ResourceDomains.getReferer(host);
    }
    options.headers['Accept'] = 'image/*,*/*;q=0.8';
  }

  /// 将会话 Cookie 写入认证图请求（忽略 Cookie 原 Domain，对齐代理行为）。
  @visibleForTesting
  static void applyAuthImageSessionCookies(
    RequestOptions options,
    List<Cookie> cookies,
  ) {
    final matched = <String>[];
    for (final cookie in cookies) {
      if (cookie.name.startsWith(ResourceDomains.cookiePrefix)) {
        matched.add('${cookie.name}=${cookie.value}');
      }
    }
    if (matched.isNotEmpty) {
      options.headers['Cookie'] = matched.join('; ');
    }
  }

  static Uri _requestUri(RequestOptions options) {
    final path = options.path;
    if (path.startsWith('http://') || path.startsWith('https://')) {
      return Uri.parse(path);
    }
    return Uri.parse('https://${ResourceDomains.apiHost}$path');
  }

  /// 服务端拒绝对话时（5xx / 403 / 429）把响应体与关键响应头写进 Talker。
  ///
  /// 只在 debug / profile 构建生效：这条日志用于定位论坛侧故障，release 下
  /// 既不诊断也没有价值，还会把服务端内容写进日志历史。
  /// TalkerDioLogger 默认不打印错误体，线上只看到 `Status: 503` 无法判断是
  /// 网关过载、php-fpm 耗尽还是 WAF 拦截。这里采样响应体前 300 字符与少量
  /// 响应头；不记录请求头、Cookie 与表单内容。
  static const Set<String> _diagnosticResponseHeaders = {
    'server',
    'x-powered-by',
    'x-tengine-error',
    'retry-after',
    'content-type',
    'x-cache',
    'cf-ray',
    'x-ratelimit-limit',
    'x-ratelimit-remaining',
  };

  static void _logRejectedResponse(DioException error) {
    if (kReleaseMode) return;
    final response = error.response;
    final status = response?.statusCode;
    if (response == null || status == null) return;
    if (status < 500 && status != 403 && status != 429) return;

    final headers = <String>[];
    for (final entry in response.headers.map.entries) {
      final key = entry.key.toLowerCase();
      if (!_diagnosticResponseHeaders.contains(key)) continue;
      headers.add('$key=${entry.value.join(",")}');
    }

    var body =
        _responseBodyText(response.data).replaceAll(RegExp(r'\s+'), ' ').trim();
    if (body.length > 300) body = '${body.substring(0, 300)}…';

    talker.debug(
      'HTTP $status ${error.requestOptions.method} '
      '${_requestUri(error.requestOptions)}'
      '${headers.isEmpty ? '' : ' | ${headers.join(' ')}'}'
      '${body.isEmpty ? '' : ' | body: $body'}',
    );
  }

  static String _responseBodyText(dynamic data) {
    if (data is String) return data;
    if (data is List<int>) return utf8.decode(data, allowMalformed: true);
    if (data == null) return '';
    return data.toString();
  }

  /// 关闭事件流。仅用于测试。
  @visibleForTesting
  Future<void> dispose() => _events.close();

  /// 直接投递一条事件。仅用于测试；生产路径由拦截器在响应/错误时发出。
  @visibleForTesting
  void debugEmit(S1HttpEvent event) => _events.add(event);
}

final httpClientProvider = Provider<S1HttpClient>((ref) {
  return S1HttpClient(ref);
});
