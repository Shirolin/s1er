import 'dart:async';
import 'dart:convert';
import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/config/resource_domains.dart';
import 'package:s1er/models/app_exceptions.dart';
import 'package:s1er/services/esa_verification_coordinator.dart';
import 'package:s1er/services/http_client.dart';

class _InMemoryCookieStorage implements Storage {
  final Map<String, String> _store = {};

  @override
  Future<void> init(bool persistSession, bool ignoreExpires) async {}

  @override
  Future<String?> read(String key) async => _store[key];

  @override
  Future<void> write(String key, String value) async {
    _store[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _store.remove(key);
  }

  @override
  Future<void> deleteAll(List<String> keys) async {
    for (final key in keys) {
      _store.remove(key);
    }
  }
}

class _FakeHttpClientAdapter implements HttpClientAdapter {
  _FakeHttpClientAdapter(this._onFetch);

  final Future<ResponseBody> Function(RequestOptions options) _onFetch;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      _onFetch(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _esaChallengeBody({int statusCode = 200}) {
  return ResponseBody.fromString(
    '<html><head><title>Verification</title></head>'
    '<body><script>window._waf_is_mobile=true;</script>'
    'Alibaba Cloud ESA - Please slide to verify</body></html>',
    statusCode,
    headers: {
      'server': ['ESA'],
      'x-tengine-error': ['denied by http_security_level'],
      'content-type': ['text/html; charset=utf-8'],
    },
  );
}

ResponseBody _okJsonBody(Map<String, dynamic> payload) {
  return ResponseBody.fromString(
    jsonEncode(payload),
    200,
    headers: {
      'server': ['ESA'],
      'content-type': ['application/json; charset=utf-8'],
    },
  );
}

List<Cookie> _sampleEsaCookies() => [
      Cookie('acw_sc__v3', 'v3-pass-token')
        ..httpOnly = true
        ..path = '/',
      Cookie('acw_tc', 'tc-token')
        ..httpOnly = true
        ..path = '/',
      Cookie('cdn_sec_tc', 'sec-token')
        ..httpOnly = true
        ..path = '/',
    ];

void main() {
  group('EsaVerificationCoordinator', () {
    test('returns false when no handler is registered', () async {
      final obtained = <List<Cookie>>[];
      final coordinator = EsaVerificationCoordinator(
        onCookiesObtained: (cookies) async => obtained.add(cookies),
      );

      expect(coordinator.hasHandler, isFalse);
      final ok = await coordinator.requestVerification(
        targetUri: Uri.parse('https://stage1st.com/2b/forum.php?mobile=2'),
      );
      expect(ok, isFalse);
      expect(obtained, isEmpty);
    });

    test('deduplicates concurrent calls via single-flight', () async {
      var handlerCalls = 0;
      final gate = Completer<List<Cookie>?>();
      final obtained = <List<Cookie>>[];

      final coordinator = EsaVerificationCoordinator(
        onCookiesObtained: (cookies) async => obtained.add(cookies),
      );
      coordinator.registerHandler((uri) {
        handlerCalls++;
        return gate.future;
      });

      final uri = Uri.parse('https://stage1st.com/2b/forum.php?mobile=2');
      final f1 = coordinator.requestVerification(targetUri: uri);
      final f2 = coordinator.requestVerification(targetUri: uri);
      final f3 = coordinator.requestVerification(targetUri: uri);

      expect(handlerCalls, 1);
      gate.complete(_sampleEsaCookies());

      final results = await Future.wait([f1, f2, f3]);
      expect(results, [true, true, true]);
      expect(handlerCalls, 1);
      expect(obtained, hasLength(1));
      expect(obtained.first.map((c) => c.name), [
        'acw_sc__v3',
        'acw_tc',
        'cdn_sec_tc',
      ]);
    });

    test('guards against immediate auto re-trigger loop after completion',
        () async {
      var now = DateTime(2026, 11, 30, 10);
      var handlerCalls = 0;

      final coordinator = EsaVerificationCoordinator(
        onCookiesObtained: (_) async {},
        cooldown: const Duration(seconds: 30),
        autoRetriggerGuard: const Duration(seconds: 10),
        now: () => now,
      );
      coordinator.registerHandler((uri) async {
        handlerCalls++;
        return _sampleEsaCookies();
      });

      final uri = Uri.parse('https://stage1st.com/2b/forum.php?mobile=2');
      expect(await coordinator.requestVerification(targetUri: uri), isTrue);
      expect(handlerCalls, 1);

      // 2 秒后再次自动触发：熔断保护生效，不重弹并转入冷却。
      now = now.add(const Duration(seconds: 2));
      expect(await coordinator.requestVerification(targetUri: uri), isFalse);
      expect(handlerCalls, 1);
      expect(coordinator.isInCooldown, isTrue);

      // 用户手动点「前往验证」仍可绕过冷却。
      expect(
        await coordinator.requestVerification(
          targetUri: uri,
          userInitiated: true,
        ),
        isTrue,
      );
      expect(handlerCalls, 2);
    });

    test('enters cooldown after cancellation and allows userInitiated bypass',
        () async {
      var now = DateTime(2026, 11, 30, 10);
      var handlerCalls = 0;
      List<Cookie>? nextResult;

      final coordinator = EsaVerificationCoordinator(
        onCookiesObtained: (_) async {},
        cooldown: const Duration(seconds: 30),
        now: () => now,
      );
      Future<List<Cookie>?> handler(Uri uri) async {
        handlerCalls++;
        return nextResult;
      }

      coordinator.registerHandler(handler);
      final uri = Uri.parse('https://stage1st.com/2b/forum.php?mobile=2');

      // 1. User cancels -> enters cooldown.
      nextResult = null;
      expect(await coordinator.requestVerification(targetUri: uri), isFalse);
      expect(coordinator.isInCooldown, isTrue);
      expect(handlerCalls, 1);

      // 2. Non-user-initiated call during cooldown returns false immediately.
      now = now.add(const Duration(seconds: 10));
      expect(await coordinator.requestVerification(targetUri: uri), isFalse);
      expect(handlerCalls, 1);

      // 3. userInitiated bypasses cooldown and clears it on success.
      nextResult = _sampleEsaCookies();
      expect(
        await coordinator.requestVerification(
          targetUri: uri,
          userInitiated: true,
        ),
        isTrue,
      );
      expect(handlerCalls, 2);
      expect(coordinator.isInCooldown, isFalse);

      // 4. Advance past the auto-retrigger guard, cancel again, then let cooldown expire after 30s.
      now = now.add(const Duration(seconds: 11));
      nextResult = const [];
      expect(await coordinator.requestVerification(targetUri: uri), isFalse);
      expect(coordinator.isInCooldown, isTrue);

      now = now.add(const Duration(seconds: 30));
      expect(coordinator.isInCooldown, isFalse);
      nextResult = _sampleEsaCookies();
      expect(await coordinator.requestVerification(targetUri: uri), isTrue);
      expect(handlerCalls, 4);

      coordinator.unregisterHandler(handler);
      expect(coordinator.hasHandler, isFalse);
    });
  });

  group('S1HttpClient ESA integration', () {
    late PersistCookieJar cookieJar;
    late Dio dio;
    late ProviderContainer container;
    late S1HttpClient client;
    late EsaVerificationCoordinator coordinator;

    void setUpClient(
      Future<ResponseBody> Function(RequestOptions options) onFetch,
    ) {
      cookieJar = PersistCookieJar(storage: _InMemoryCookieStorage());
      dio = Dio()..httpClientAdapter = _FakeHttpClientAdapter(onFetch);

      late S1HttpClient createdClient;
      coordinator = EsaVerificationCoordinator(
        onCookiesObtained: (cookies) => createdClient.mergeEsaCookies(cookies),
      );
      container = ProviderContainer(
        overrides: [
          esaVerificationCoordinatorProvider.overrideWithValue(coordinator),
        ],
      );
      createdClient = S1HttpClient.test(
        container,
        dio,
        cookieJar: cookieJar,
        attachInterceptors: true,
        delay: (_) async {},
      );
      client = createdClient;
    }

    tearDown(() async {
      await client.dispose();
      container.dispose();
    });

    test('mergeEsaCookies preserves existing login cookies', () async {
      setUpClient((_) async => _okJsonBody({'ok': true}));

      final apiUri = Uri.parse('https://${ResourceDomains.apiHost}/2b/');
      await cookieJar.saveFromResponse(apiUri, [
        Cookie('${ResourceDomains.cookiePrefix}auth', 'login-auth-value')
          ..path = '/',
        Cookie('${ResourceDomains.cookiePrefix}saltkey', 'salt-value')
          ..path = '/',
      ]);

      await client.mergeEsaCookies([
        ..._sampleEsaCookies(),
        Cookie('unrelated_cookie', 'ignore-me'),
      ]);

      final loaded = await cookieJar.loadForRequest(
        Uri.parse('https://${ResourceDomains.apiHost}/2b/api/mobile/index.php'),
      );
      final byName = {for (final c in loaded) c.name: c.value};

      expect(byName['${ResourceDomains.cookiePrefix}auth'], 'login-auth-value');
      expect(byName['${ResourceDomains.cookiePrefix}saltkey'], 'salt-value');
      expect(byName['acw_sc__v3'], 'v3-pass-token');
      expect(byName['acw_tc'], 'tc-token');
      expect(byName['cdn_sec_tc'], 'sec-token');
      expect(byName.containsKey('unrelated_cookie'), isFalse);
    });

    test('auto-retries GET after ESA verification with merged cookies',
        () async {
      var attempts = 0;
      String? retryCookieHeader;

      setUpClient((options) async {
        attempts++;
        if (attempts == 1) {
          return _esaChallengeBody(statusCode: 200);
        }
        retryCookieHeader = options.headers['cookie']?.toString() ??
            options.headers['Cookie']?.toString();
        return _okJsonBody({
          'Variables': {'formhash': 'abc12345'},
        });
      });

      final apiUri = Uri.parse('https://${ResourceDomains.apiHost}/2b/');
      await cookieJar.saveFromResponse(apiUri, [
        Cookie('${ResourceDomains.cookiePrefix}auth', 'keep-login')..path = '/',
      ]);

      var handlerCalls = 0;
      coordinator.registerHandler((uri) async {
        handlerCalls++;
        return _sampleEsaCookies();
      });

      final response = await client.get(
        'https://stage1st.com/2b/api/mobile/index.php?module=forumindex',
      );

      expect(attempts, 2);
      expect(handlerCalls, 1);
      expect(response.statusCode, 200);
      expect(retryCookieHeader, contains('acw_sc__v3=v3-pass-token'));
      expect(
        retryCookieHeader,
        contains('${ResourceDomains.cookiePrefix}auth=keep-login'),
      );
    });

    test('auto-retries GET when ESA challenge returns HTTP 403 error',
        () async {
      var attempts = 0;
      setUpClient((options) async {
        attempts++;
        if (attempts == 1) {
          return _esaChallengeBody(statusCode: 403);
        }
        return _okJsonBody({'ok': true});
      });

      coordinator.registerHandler((_) async => _sampleEsaCookies());

      final response = await client.get(
        'https://stage1st.com/2b/api/mobile/index.php?module=forumindex',
      );

      expect(attempts, 2);
      expect(response.statusCode, 200);
    });

    test('stops after one retry when retried GET is still blocked by ESA',
        () async {
      var attempts = 0;
      setUpClient((_) async {
        attempts++;
        return _esaChallengeBody(statusCode: 200);
      });

      var handlerCalls = 0;
      coordinator.registerHandler((_) async {
        handlerCalls++;
        return _sampleEsaCookies();
      });

      await expectLater(
        client.get('https://stage1st.com/2b/api/mobile/index.php'),
        throwsA(
          isA<DioException>().having(
            (e) => e.error,
            'error',
            isA<HumanVerificationRequiredException>(),
          ),
        ),
      );

      expect(attempts, 2);
      expect(handlerCalls, 1);
    });

    test('does not auto-replay POST requests when blocked by ESA', () async {
      var attempts = 0;
      var handlerCalls = 0;

      setUpClient((_) async {
        attempts++;
        return _esaChallengeBody(statusCode: 200);
      });

      coordinator.registerHandler((_) async {
        handlerCalls++;
        return _sampleEsaCookies();
      });

      await expectLater(
        client.post(
          'https://stage1st.com/2b/api/mobile/index.php?module=sendreply',
          data: {'message': 'hello'},
        ),
        throwsA(
          isA<DioException>().having(
            (e) => e.error,
            'error',
            isA<HumanVerificationRequiredException>(),
          ),
        ),
      );

      expect(attempts, 1);
      expect(handlerCalls, 0);
    });

    test('does not trigger verification for silent GET requests', () async {
      var handlerCalls = 0;
      setUpClient((_) async => _esaChallengeBody(statusCode: 200));

      coordinator.registerHandler((_) async {
        handlerCalls++;
        return _sampleEsaCookies();
      });

      await expectLater(
        client.get(
          'https://stage1st.com/2b/api/mobile/index.php?module=mynotelist',
          options: Options(extra: const {'s1Silent': true}),
        ),
        throwsA(
          isA<DioException>().having(
            (e) => e.error,
            'error',
            isA<HumanVerificationRequiredException>(),
          ),
        ),
      );

      expect(handlerCalls, 0);
    });

    test(
        'mergeEsaCookies replaces stale domain/host ESA cookies without duplicating or dropping login cookies',
        () async {
      setUpClient((_) async => _okJsonBody({'ok': true}));
      final apiUri = Uri.parse('https://${ResourceDomains.apiHost}/');

      // 模拟此前同时存在登录态 Cookie、旧 Domain ESA Cookie 与旧 Host-Only ESA Cookie。
      await cookieJar.saveFromResponse(apiUri, [
        Cookie('B7Y9_2f85_auth', 'keep-login')
          ..domain = '.${ResourceDomains.apiHost}'
          ..path = '/',
        Cookie('acw_sc__v3', 'old-domain-token')
          ..domain = ResourceDomains.apiHost
          ..path = '/',
        Cookie('acw_tc', 'old-host-tc')..path = '/',
      ]);

      await client.mergeEsaCookies([
        Cookie('acw_sc__v3', 'new-mobile-token')
          ..domain = ResourceDomains.apiHost
          ..path = '/',
        Cookie('acw_tc', 'new-host-tc')..path = '/',
      ]);

      final loaded = await cookieJar.loadForRequest(
        Uri.parse('https://${ResourceDomains.apiHost}/2b/api/mobile/index.php'),
      );
      final v3List = loaded.where((c) => c.name == 'acw_sc__v3').toList();
      final tcList = loaded.where((c) => c.name == 'acw_tc').toList();
      final authList = loaded.where((c) => c.name == 'B7Y9_2f85_auth').toList();

      expect(v3List, hasLength(1));
      expect(v3List.single.value, 'new-mobile-token');
      expect(tcList, hasLength(1));
      expect(tcList.single.value, 'new-host-tc');
      expect(authList, hasLength(1));
      expect(authList.single.value, 'keep-login');
    });
  });
}
