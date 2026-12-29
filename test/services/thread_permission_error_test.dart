import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/providers/post_provider.dart';
import 'package:s1er/providers/reading_history_provider.dart';
import 'package:s1er/providers/thread_open_intent_provider.dart';
import 'package:s1er/services/api_service.dart';
import 'package:s1er/services/discuz_parser.dart';
import 'package:s1er/services/http_client.dart';
import 'package:s1er/utils/error_handler.dart';

/// 回归测试（Issue #69）：
/// 带阅读权限的帖子（如 20 权限）在 Discuz Mobile API 返回 `Message` 拦截
/// （无论响应是否附带 `Variables.thread`）时，不得静默返回空 `postlist`
/// 落入「暂无回复」，必须抛出携带服务端原因的 [DiscuzMessageException]。
void main() {
  group(
      'Issue #69: readperm / Discuz Message error on viewthread & forumdisplay',
      () {
    ApiService buildApi(Map<String, dynamic> payload) {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final dio = Dio()..httpClientAdapter = _StaticJsonAdapter(payload);
      final client = S1HttpClient.test(container, dio);
      return ApiService(client);
    }

    test(
        'getThreadDetail throws DiscuzMessageException without Variables.thread',
        () async {
      final api = buildApi({
        'Version': '4',
        'Variables': {
          'member_uid': '12345',
          'readaccess': '10',
        },
        'Message': {
          'messageval': 'thread_nopermission',
          'messagestr': '抱歉，本帖要求阅读权限高于 20 才能浏览',
        },
      });

      await expectLater(
        () => api.getThreadDetail('2000001'),
        throwsA(
          isA<DiscuzMessageException>()
              .having((e) => e.message, 'message', '抱歉，本帖要求阅读权限高于 20 才能浏览')
              .having((e) => e.messageVal, 'messageVal', 'thread_nopermission')
              .having((e) => e.isPermissionDenied, 'isPermissionDenied', isTrue)
              .having((e) => e.requiresLogin, 'requiresLogin', isFalse),
        ),
      );
    });

    test(
        'getThreadDetail throws DiscuzMessageException when thread_nopermission//1 WITH Variables.thread and empty postlist',
        () async {
      final api = buildApi({
        'Version': '4',
        'Variables': {
          'member_uid': '12345',
          'readaccess': '10',
          'thread': {
            'tid': '2000001',
            'subject': '权限帖标题',
            'readperm': '20',
          },
          'postlist': <dynamic>[],
        },
        'Message': {
          'messageval': 'thread_nopermission//1',
          'messagestr': '抱歉，本帖要求阅读权限高于 20 才能浏览',
        },
      });

      await expectLater(
        () => api.getThreadDetail('2000001'),
        throwsA(
          isA<DiscuzMessageException>()
              .having((e) => e.message, 'message', '抱歉，本帖要求阅读权限高于 20 才能浏览')
              .having((e) => e.messageVal, 'messageVal', 'thread_nopermission')
              .having((e) => e.isPermissionDenied, 'isPermissionDenied', isTrue)
              .having((e) => e.requiresLogin, 'requiresLogin', isFalse),
        ),
      );
    });

    test('guest thread_nopermission sets requiresLogin=true', () async {
      final api = buildApi({
        'Version': '4',
        'Variables': {
          'member_uid': '0',
          'readaccess': '0',
        },
        'Message': {
          'messageval': 'thread_nopermission//1',
          'messagestr': '抱歉，本帖要求阅读权限高于 20 才能浏览',
        },
      });

      await expectLater(
        () => api.getThreadDetail('2000001'),
        throwsA(
          isA<DiscuzMessageException>()
              .having((e) => e.message, 'message', '抱歉，本帖要求阅读权限高于 20 才能浏览')
              .having((e) => e.requiresLogin, 'requiresLogin', isTrue),
        ),
      );
    });

    test('bare messageval without messagestr falls back to friendly message',
        () async {
      final api = buildApi({
        'Version': '4',
        'Variables': {
          'member_uid': '12345',
        },
        'Message': {
          'messageval': 'thread_nopermission//1',
          'messagestr': '',
        },
      });

      await expectLater(
        () => api.getThreadDetail('2000001'),
        throwsA(
          isA<DiscuzMessageException>()
              .having((e) => e.message, 'message', contains('阅读权限不足'))
              .having((e) => e.messageVal, 'messageVal', 'thread_nopermission'),
        ),
      );
    });

    test('postProvider enters error state instead of empty posts (暂无回复)',
        () async {
      final dio = Dio()
        ..httpClientAdapter = _StaticJsonAdapter({
          'Version': '4',
          'Variables': {
            'member_uid': '12345',
            'readaccess': '10',
            'thread': {
              'tid': '2000001',
              'subject': '权限帖标题',
              'readperm': '20',
            },
            'postlist': <dynamic>[],
          },
          'Message': {
            'messageval': 'thread_nopermission//1',
            'messagestr': '抱歉，本帖要求阅读权限高于 20 才能浏览',
          },
        });
      late ProviderContainer container;
      container = ProviderContainer(
        overrides: [
          httpClientProvider.overrideWith(
            (ref) => S1HttpClient.test(container, dio),
          ),
          readingRecordProvider('2000001').overrideWithValue(null),
          threadOpenIntentProvider('2000001').overrideWithValue(null),
        ],
      );
      addTearDown(container.dispose);

      await expectLater(
        container.read(postProvider('2000001').future),
        throwsA(
          isA<DiscuzMessageException>()
              .having((e) => e.message, 'message', '抱歉，本帖要求阅读权限高于 20 才能浏览'),
        ),
      );
    });

    test('getThreadListRaw throws when forum_nopermission with empty list',
        () async {
      final api = buildApi({
        'Version': '4',
        'Variables': {
          'member_uid': '12345',
          'forum_threadlist': <dynamic>[],
        },
        'Message': {
          'messageval': 'forum_nopermission',
          'messagestr': '抱歉，您没有权限访问该版块',
        },
      });

      await expectLater(
        () => api.getThreadListRaw('75'),
        throwsA(
          isA<DiscuzMessageException>()
              .having((e) => e.message, 'message', '抱歉，您没有权限访问该版块')
              .having(
                (e) => e.isPermissionDenied,
                'isPermissionDenied',
                isTrue,
              ),
        ),
      );
    });

    test(
        'getThreadDetail still allows empty postlist when no error Message (e.g. author filter)',
        () async {
      final api = buildApi({
        'Version': '4',
        'Variables': {
          'member_uid': '12345',
          'thread': {
            'tid': '2000001',
            'subject': '普通帖',
          },
          'postlist': <dynamic>[],
        },
      });

      final json = await api.getThreadDetail('2000001', authorId: '999');
      expect(json['Variables'], isA<Map<String, dynamic>>());
    });

    test('shouldSkipProviderAutoRetry skips permission/login/maintenance/ESA',
        () {
      expect(
        shouldSkipProviderAutoRetry(
          const DiscuzMessageException(
            message: '抱歉，本帖要求阅读权限高于 20 才能浏览',
            messageVal: 'thread_nopermission',
          ),
        ),
        isTrue,
      );
      expect(shouldSkipProviderAutoRetry(LoginRequiredException()), isTrue);
      expect(shouldSkipProviderAutoRetry(ServerMaintenanceException()), isTrue);
      expect(
        shouldSkipProviderAutoRetry(
          DioException(
            requestOptions: RequestOptions(path: '/'),
            type: DioExceptionType.connectionTimeout,
          ),
        ),
        isFalse,
      );
    });

    test(
      'hasThreadDetailData and hasThreadListData return false for permission-blocked payloads',
      () {
        final blockedDetail = <String, dynamic>{
          'Version': '4',
          'Variables': {
            'member_uid': '12345',
            'thread': {'tid': '2000001', 'readperm': '20'},
            'postlist': <dynamic>[],
          },
          'Message': {
            'messageval': 'thread_nopermission//1',
            'messagestr': '抱歉，本帖要求阅读权限高于 20 才能浏览',
          },
        };
        final blockedList = <String, dynamic>{
          'Version': '4',
          'Variables': {
            'member_uid': '12345',
            'forum_threadlist': <dynamic>[],
          },
          'Message': {
            'messageval': 'forum_nopermission',
            'messagestr': '抱歉，您没有权限访问该版块',
          },
        };

        expect(DiscuzParser.hasThreadDetailData(blockedDetail), isFalse);
        expect(DiscuzParser.hasThreadListData(blockedList), isFalse);
      },
    );

    test(
      'getThreadDetail, fetchThreadReplies, and getThreadListRaw check structure without constructing models',
      () async {
        // Non-Map list items would throw TypeError if parsePostList/parseThreadList ran.
        final detailApi = buildApi({
          'Version': '4',
          'Variables': {
            'thread': {'tid': '2000001', 'replies': '88'},
            'postlist': ['sentinel'],
          },
        });
        final detail = await detailApi.getThreadDetail('2000001');
        expect(DiscuzParser.hasThreadDetailData(detail), isTrue);
        expect(await detailApi.fetchThreadReplies('2000001'), 88);

        final listApi = buildApi({
          'Version': '4',
          'Variables': {
            'forum_threadlist': ['sentinel'],
          },
        });
        final listRaw = await listApi.getThreadListRaw('75');
        expect(DiscuzParser.hasThreadListData(listRaw), isTrue);
      },
    );
  });
}

class _StaticJsonAdapter implements HttpClientAdapter {
  _StaticJsonAdapter(this.payload);

  final Map<String, dynamic> payload;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString(
      jsonEncode(payload),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
