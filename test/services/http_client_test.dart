import 'dart:convert';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/config/resource_domains.dart';
import 'package:s1er/services/api_service.dart';
import 'package:s1er/services/formhash_service.dart';
import 'package:s1er/services/http_client.dart';
import 'package:s1er/services/s1_http_event.dart';
import 'package:s1er/utils/server_notice.dart';

void main() {
  test('auth image headers set Referer and Accept', () {
    final options = RequestOptions(
      path: 'https://img.stage1st.com/forum/a.png',
    );
    S1HttpClient.applyAuthImageHeaders(options);
    expect(options.headers['Referer'], ResourceDomains.defaultReferer);
    expect(options.headers['Accept'], 'image/*,*/*;q=0.8');
  });

  test('auth image headers keep an existing Referer', () {
    final options = RequestOptions(
      path: 'https://img.stage1st.com/forum/a.png',
      headers: {'Referer': 'https://stage1st.com/2b/forum.php'},
    );
    S1HttpClient.applyAuthImageHeaders(options);
    expect(options.headers['Referer'], 'https://stage1st.com/2b/forum.php');
  });

  test('auth image session cookies copy API-domain cookies', () {
    final options = RequestOptions(
      path: 'https://img.stage1st.com/forum/a.png',
    );
    S1HttpClient.applyAuthImageSessionCookies(options, [
      Cookie('${ResourceDomains.cookiePrefix}auth', 'token')..path = '/',
      Cookie('${ResourceDomains.cookiePrefix}saltkey', 'salt')..path = '/',
      Cookie('unrelated', 'nope')..path = '/',
    ]);
    expect(
      options.headers['Cookie'],
      '${ResourceDomains.cookiePrefix}auth=token; '
      '${ResourceDomains.cookiePrefix}saltkey=salt',
    );
  });

  test('serializes concurrent request rate-limit admission', () async {
    var now = DateTime(2026);
    final waits = <Duration>[];
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final client = S1HttpClient.test(
      container,
      Dio(),
      now: () => now,
      delay: (duration) async {
        waits.add(duration);
        now = now.add(duration);
      },
    );

    await Future.wait(
      List.generate(5, (_) => client.debugEnforceRateLimit()),
    );

    expect(waits, [const Duration(seconds: 1), const Duration(seconds: 1)]);
  });

  test('media rate limit uses a separate bucket at the same cap', () async {
    var now = DateTime(2026);
    final waits = <Duration>[];
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final client = S1HttpClient.test(
      container,
      Dio(),
      now: () => now,
      delay: (duration) async {
        waits.add(duration);
        now = now.add(duration);
      },
    );

    // API 与媒体各 2/s：互不抢队列，合计可同时进 4 个。
    await Future.wait([
      client.debugEnforceRateLimit(),
      client.debugEnforceRateLimit(),
      client.debugEnforceRateLimit(isMedia: true),
      client.debugEnforceRateLimit(isMedia: true),
    ]);
    expect(waits, isEmpty);

    // 再挤一个媒体请求会进入下一秒窗口。
    await client.debugEnforceRateLimit(isMedia: true);
    expect(waits, [const Duration(seconds: 1)]);
  });

  group('unreadNoticeFromResponse', () {
    test('extracts notice map from Map response', () {
      final event = S1HttpClient.unreadNoticeFromResponse({
        'Variables': {
          'notice': {'newpm': '3', 'newprompt': '1'},
        },
      });
      expect(event, isA<S1UnreadNoticeEvent>());
      expect(event!.noticeMap['newpm'], '3');
    });

    test('parses JSON string response', () {
      final event = S1HttpClient.unreadNoticeFromResponse(
        '{"Variables":{"notice":{"newpm":"2"}}}',
      );
      expect(event?.noticeMap['newpm'], '2');
    });

    test('returns null when notice is absent', () {
      expect(
        S1HttpClient.unreadNoticeFromResponse({
          'Variables': <String, dynamic>{},
        }),
        isNull,
      );
      expect(S1HttpClient.unreadNoticeFromResponse('not json'), isNull);
      expect(S1HttpClient.unreadNoticeFromResponse(null), isNull);
    });
  });

  group('onResponse single-pass JSON decoding', () {
    test(
      'decodes JSON string response once across interceptor helpers and ApiService.ensureJson',
      () async {
        const rawJson = '{"Variables":{'
            '"formhash":"ab12cd34",'
            '"notice":{"newpm":"2","newprompt":"5"},'
            '"error":"维护公告原文"'
            '}}';
        var decodeCalls = 0;
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final dio = Dio()
          ..httpClientAdapter = _StaticResponseAdapter(
            body: rawJson,
            contentType: 'text/html; charset=utf-8',
          );
        final client = S1HttpClient.test(
          container,
          dio,
          attachInterceptors: true,
          jsonDecoder: (source) {
            decodeCalls++;
            return jsonDecode(source);
          },
        );
        addTearDown(client.dispose);

        final events = <S1HttpEvent>[];
        final sub = client.events.listen(events.add);
        addTearDown(sub.cancel);

        final response = await client.get(
          'https://stage1st.com/2b/api/mobile/index.php?module=forumindex',
        );
        await Future<void>.delayed(Duration.zero);

        expect(decodeCalls, 1);
        expect(response.data, isA<Map<String, dynamic>>());

        final ensured = ApiService.ensureJson(response.data);
        expect(identical(ensured, response.data), isTrue);
        expect(ensured, jsonDecode(rawJson));
        expect(decodeCalls, 1);

        expect(
          client.currentFormhash,
          FormhashExtractor.fromApiResponse(rawJson),
        );
        expect(client.currentFormhash, 'ab12cd34');

        final unreadEvent = events.whereType<S1UnreadNoticeEvent>().single;
        final expectedUnread = S1HttpClient.unreadNoticeFromResponse(rawJson)!;
        expect(unreadEvent.noticeMap, expectedUnread.noticeMap);

        final noticeEvent = events.whereType<S1ServerNoticeEvent>().single;
        expect(noticeEvent.message, ServerNotice.fromResponseBody(rawJson));
        expect(noticeEvent.message, '维护公告原文');
      },
    );

    test(
      'keeps ResponseType.plain valid JSON as raw String while decoding once for helpers',
      () async {
        const rawJson =
            '{"Variables":{"formhash":"plain123","notice":{"newpm":"1"}}}';
        var decodeCalls = 0;
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final dio = Dio()
          ..httpClientAdapter = _StaticResponseAdapter(
            body: rawJson,
            contentType: 'application/json; charset=utf-8',
          );
        final client = S1HttpClient.test(
          container,
          dio,
          attachInterceptors: true,
          jsonDecoder: (source) {
            decodeCalls++;
            return jsonDecode(source);
          },
        );
        addTearDown(client.dispose);

        final response = await client.get(
          'https://stage1st.com/2b/api/mobile/index.php?module=forumindex',
          options: Options(responseType: ResponseType.plain),
        );

        expect(decodeCalls, 1);
        expect(response.data, isA<String>());
        expect(response.data, rawJson);
        expect(client.currentFormhash, 'plain123');
      },
    );

    test(
      'keeps dark room malformed JSON (bare numeric keys) as raw String without throwing',
      () async {
        const darkRoomBody =
            '{"message":"1|576523","data":{576523:{"uid":"123","username":"bad"}}}';
        var decodeCalls = 0;
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final dio = Dio()
          ..httpClientAdapter = _StaticResponseAdapter(
            body: darkRoomBody,
            contentType: 'text/html; charset=utf-8',
          );
        final client = S1HttpClient.test(
          container,
          dio,
          attachInterceptors: true,
          jsonDecoder: (source) {
            decodeCalls++;
            return jsonDecode(source);
          },
        );
        addTearDown(client.dispose);

        final response = await client.get(
          'https://stage1st.com/2b/forum.php?mod=misc&action=showdarkroom&ajaxdata=json',
          options: Options(responseType: ResponseType.plain),
        );

        expect(decodeCalls, 1);
        expect(response.data, isA<String>());
        expect(response.data, darkRoomBody);
      },
    );

    test(
      'keeps non-plain malformed JSON and HTML responses untouched as String',
      () async {
        const malformed = '{not valid json';
        const html = '<!DOCTYPE html><html><body>'
            '<div id="messagetext" class="alert_error"><p>站点维护中</p></div>'
            '</body></html>';
        var decodeCalls = 0;
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final adapter = _StaticResponseAdapter(
          body: malformed,
          contentType: 'text/html; charset=utf-8',
        );
        final dio = Dio()..httpClientAdapter = adapter;
        final client = S1HttpClient.test(
          container,
          dio,
          attachInterceptors: true,
          jsonDecoder: (source) {
            decodeCalls++;
            return jsonDecode(source);
          },
        );
        addTearDown(client.dispose);

        final events = <S1HttpEvent>[];
        final sub = client.events.listen(events.add);
        addTearDown(sub.cancel);

        final malformedResponse = await client.get(
          'https://stage1st.com/2b/api/mobile/index.php?module=forumindex',
        );
        expect(decodeCalls, 1);
        expect(malformedResponse.data, malformed);

        adapter.body = html;
        final htmlResponse = await client.get(
          'https://stage1st.com/2b/api/mobile/index.php?module=forumindex',
        );
        await Future<void>.delayed(Duration.zero);

        expect(decodeCalls, 1);
        expect(htmlResponse.data, html);
        expect(
          events.whereType<S1ServerNoticeEvent>().single.message,
          '站点维护中',
        );
      },
    );
  });
}

class _StaticResponseAdapter implements HttpClientAdapter {
  _StaticResponseAdapter({
    required this.body,
    required this.contentType,
  });

  String body;
  final String contentType;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString(
      body,
      200,
      headers: {
        Headers.contentTypeHeader: [contentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
