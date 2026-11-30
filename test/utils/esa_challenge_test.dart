import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/config/api_config.dart';
import 'package:s1er/models/app_exceptions.dart';
import 'package:s1er/utils/error_handler.dart';
import 'package:s1er/utils/esa_challenge.dart';

void main() {
  RequestOptions req([String path = 'https://stage1st.com/2b/forum.php']) =>
      RequestOptions(path: path);

  group('EsaChallengeDetector', () {
    test('verificationUrl targets S1 mobile forum entry', () {
      expect(
        EsaChallengeDetector.verificationUrl,
        '${ApiConfig.baseUrl}/forum.php?mobile=2',
      );
    });

    test('detects HTTP 200 ESA challenge via X-Tengine-Error header', () {
      final response = Response<dynamic>(
        requestOptions: req(),
        statusCode: 200,
        headers: Headers.fromMap({
          'server': ['ESA'],
          'x-tengine-error': ['denied by http_security_level'],
          'content-type': ['text/html; charset=utf-8'],
        }),
        data: '<html><body><script>window._waf_is_mobile=true;</script>'
            'Alibaba Cloud ESA</body></html>',
      );

      expect(EsaChallengeDetector.isChallengeResponse(response), isTrue);
    });

    test('detects HTTP 200/403/405/503 ESA challenge via server + HTML markers',
        () {
      for (final status in [200, 403, 405, 503]) {
        final response = Response<dynamic>(
          requestOptions: req(),
          statusCode: status,
          headers: Headers.fromMap({
            'server': ['ESA'],
            'content-type': ['text/html'],
          }),
          data: '<html><body>Please slide to verify</body></html>',
        );

        expect(
          EsaChallengeDetector.isChallengeResponse(response),
          isTrue,
          reason: 'status=$status should be detected as ESA challenge',
        );
      }
    });

    test('returns false for binary List<int> responses even with ESA headers',
        () {
      final response = Response<dynamic>(
        requestOptions: req(),
        statusCode: 200,
        headers: Headers.fromMap({
          'server': ['ESA'],
          'x-tengine-error': ['denied by http_security_level'],
          'content-type': ['image/png'],
        }),
        data: <int>[137, 80, 78, 71],
      );

      expect(EsaChallengeDetector.isChallengeResponse(response), isFalse);
    });

    test('does not misclassify Discuz maintenance HTML page behind ESA', () {
      final response = Response<dynamic>(
        requestOptions: req(),
        statusCode: 200,
        headers: Headers.fromMap({
          'server': ['ESA'],
          'content-type': ['text/html; charset=utf-8'],
        }),
        data: '<html><body><div id="messagetext"><p>站点维护中，请稍后再试</p></div>'
            '</body></html>',
      );

      expect(EsaChallengeDetector.isChallengeResponse(response), isFalse);
    });

    test('does not misclassify JSON API responses mentioning ESA', () {
      final mapResponse = Response<dynamic>(
        requestOptions: req(),
        statusCode: 200,
        headers: Headers.fromMap({
          'server': ['ESA'],
          'content-type': ['application/json; charset=utf-8'],
        }),
        data: {'message': 'Alibaba Cloud ESA'},
      );
      final jsonStringResponse = Response<dynamic>(
        requestOptions: req(),
        statusCode: 200,
        headers: Headers.fromMap({
          'server': ['ESA'],
        }),
        data:
            '{"Variables":{"post":"Alibaba Cloud ESA Please slide to verify"}}',
      );

      expect(EsaChallengeDetector.isChallengeResponse(mapResponse), isFalse);
      expect(
        EsaChallengeDetector.isChallengeResponse(jsonStringResponse),
        isFalse,
      );
    });

    test('returns false for non-ESA 403/503 pages', () {
      final response = Response<dynamic>(
        requestOptions: req(),
        statusCode: 503,
        headers: Headers.fromMap({
          'server': ['nginx'],
          'content-type': ['text/html'],
        }),
        data: '<html><body>503 Service Temporarily Unavailable</body></html>',
      );

      expect(EsaChallengeDetector.isChallengeResponse(response), isFalse);
    });

    test('isChallengeError delegates to error.response', () {
      final challengeError = DioException(
        requestOptions: req(),
        response: Response<dynamic>(
          requestOptions: req(),
          statusCode: 403,
          headers: Headers.fromMap({
            'x-tengine-error': ['denied by http_security_level'],
          }),
          data: '<html>blocked</html>',
        ),
        type: DioExceptionType.badResponse,
      );
      final networkError = DioException(
        requestOptions: req(),
        type: DioExceptionType.connectionError,
      );

      expect(EsaChallengeDetector.isChallengeError(challengeError), isTrue);
      expect(EsaChallengeDetector.isChallengeError(networkError), isFalse);
    });

    test('isEsaCookieName and filterEsaCookies match only valid ESA cookies',
        () {
      expect(EsaChallengeDetector.isEsaCookieName('acw_tc'), isTrue);
      expect(EsaChallengeDetector.isEsaCookieName('cdn_sec_tc'), isTrue);
      expect(EsaChallengeDetector.isEsaCookieName('acw_sc__v3'), isTrue);
      expect(EsaChallengeDetector.isEsaCookieName('acw_sc__v2'), isTrue);
      expect(EsaChallengeDetector.isEsaCookieName('B7Y9_2f85_auth'), isFalse);
      expect(EsaChallengeDetector.isEsaCookieName('session_id'), isFalse);

      final filtered = EsaChallengeDetector.filterEsaCookies([
        Cookie('B7Y9_2f85_auth', 'user-token'),
        Cookie('acw_sc__v3', 'pass-token'),
        Cookie('acw_tc', 'tc-token'),
        Cookie('cdn_sec_tc', 'sec-token'),
        Cookie('acw_sc__v2', ''),
      ]);

      expect(
        filtered.map((c) => c.name).toList(),
        ['acw_sc__v3', 'acw_tc', 'cdn_sec_tc'],
      );
    });
  });

  group('HumanVerificationRequiredException error handling', () {
    test('unwrapServerNotice and userFacingError handle ESA exception', () {
      final uri = Uri.parse('https://stage1st.com/2b/forum.php?mobile=2');
      final inner = HumanVerificationRequiredException(requestUri: uri);
      final dioError = DioException(
        requestOptions: req(uri.toString()),
        type: DioExceptionType.badResponse,
        error: inner,
      );

      expect(unwrapServerNotice(dioError), same(inner));
      expect(userFacingError(dioError), 'Stage1st 需要进行人机安全验证');
      expect(userFacingError(inner), 'Stage1st 需要进行人机安全验证');
    });
  });
}
