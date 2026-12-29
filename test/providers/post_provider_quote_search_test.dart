import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/config/constants.dart';
import 'package:s1er/models/pinned_thread.dart';
import 'package:s1er/models/thread_open_intent.dart';
import 'package:s1er/providers/pinned_threads_provider.dart';
import 'package:s1er/providers/post_provider.dart';
import 'package:s1er/providers/reading_history_provider.dart';
import 'package:s1er/providers/thread_open_intent_provider.dart';
import 'package:s1er/providers/thread_rate_logs_provider.dart';
import 'package:s1er/services/http_client.dart';

class _SpyPinnedThreadsNotifier extends PinnedThreadsNotifier {
  _SpyPinnedThreadsNotifier(this._initial);

  final List<PinnedThread> _initial;
  int markOpenedCalls = 0;

  @override
  List<PinnedThread> build() => _initial;

  @override
  void markOpened(String tid, int replies) {
    markOpenedCalls++;
  }
}

class _QuoteScanAdapter implements HttpClientAdapter {
  _QuoteScanAdapter({
    this.pageLatency = const Duration(milliseconds: 150),
    this.perPageLatency = const {},
    this.totalReplies = 399, // ceil(400 / 40) = 10 pages
    this.quotePages = const {},
    this.failPages = const {},
    this.failV4With503OnScanPages = false,
    this.initialPage = 1,
    this.onPageStarted,
  });

  final Duration pageLatency;
  final Map<int, Duration> perPageLatency;
  final int totalReplies;
  final Set<int> quotePages;
  final Set<int> failPages;
  final bool failV4With503OnScanPages;
  final int initialPage;
  final void Function(int page)? onPageStarted;

  final requestedPages = <int>[];
  final startedBatches = <List<int>>[];
  final pageHtmlRequests = <Uri>[];
  int currentInFlight = 0;
  int maxObservedInFlight = 0;
  List<int>? _activeBatch;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final uri = options.uri;

    if (uri.query.contains('mod=viewthread')) {
      pageHtmlRequests.add(uri);
      return ResponseBody.fromString('<html></html>', 200);
    }

    if (uri.query.contains('module=viewthread')) {
      final page = int.tryParse(uri.queryParameters['page'] ?? '1') ?? 1;
      final requestedVersion = uri.queryParameters['version'] ?? '4';
      final isScanRequest = page != initialPage;

      if (isScanRequest && requestedVersion == '4') {
        if (currentInFlight == 0) {
          _activeBatch = <int>[];
          startedBatches.add(_activeBatch!);
        }
        _activeBatch?.add(page);
      }

      if (isScanRequest) {
        currentInFlight++;
        if (currentInFlight > maxObservedInFlight) {
          maxObservedInFlight = currentInFlight;
        }
        onPageStarted?.call(page);
      }

      try {
        if (isScanRequest) {
          final delay = perPageLatency[page] ?? pageLatency;
          if (delay > Duration.zero) {
            await Future<void>.delayed(delay);
          }
        }

        if (failPages.contains(page)) {
          throw DioException(
            requestOptions: options,
            type: DioExceptionType.badResponse,
            response: Response(requestOptions: options, statusCode: 500),
            message: 'simulated page $page error',
          );
        }

        if (failV4With503OnScanPages &&
            isScanRequest &&
            requestedVersion == '4') {
          throw DioException(
            requestOptions: options,
            type: DioExceptionType.badResponse,
            response: Response(requestOptions: options, statusCode: 503),
            message: 'simulated v4 503',
          );
        }

        requestedPages.add(page);

        final posts = <Map<String, dynamic>>[
          if (page == initialPage)
            {
              'pid': '1001',
              'author': 'banned_user',
              'authorid': '99',
              'message': '提示: 作者被禁止或删除 内容自动屏蔽',
              'dateline': '1700000000',
              'floor': '2',
            }
          else if (quotePages.contains(page))
            {
              'pid': '${page * 100}',
              'author': 'quoter_p$page',
              'authorid': '${200 + page}',
              'message':
                  '[quote][size=2][url=forum.php?mod=redirect&goto=findpost&pid=1001&ptid=100]banned_user[/url] 发表于 2026-07-22 10:00[/size]\nrecovered from page $page[/quote]\nreply',
              'dateline': '1700000100',
              'floor': '${(page - 1) * 40 + 1}',
            }
          else
            {
              'pid': '${page * 100}',
              'author': 'normal_user',
              'authorid': '201',
              'message': 'regular post on page $page',
              'dateline': '1700000100',
              'floor': '${(page - 1) * 40 + 1}',
            },
        ];

        final variables = <String, dynamic>{
          'ppp': '40',
          'thread': {
            'subject': 'Test Multi-page Thread',
            'fid': '4',
            'replies': '$totalReplies',
            'allowreply': '1',
          },
          'postlist': posts,
        };
        if (requestedVersion == '4') {
          variables['commentcount'] = {'${page * 100}': 1};
        }

        return ResponseBody.fromString(
          jsonEncode({
            'Version': requestedVersion,
            'Variables': variables,
          }),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      } finally {
        if (isScanRequest) {
          currentInFlight--;
        }
      }
    }

    return ResponseBody.fromString('{}', 200);
  }
}

void main() {
  group('PostNotifier.searchCrossPageQuotes', () {
    late ProviderContainer container;

    ProviderContainer buildContainer(
      _QuoteScanAdapter adapter, {
      int openPage = 1,
      _SpyPinnedThreadsNotifier? spyPinned,
    }) {
      final dio = Dio()..httpClientAdapter = adapter;
      late ProviderContainer c;
      c = ProviderContainer(
        overrides: [
          httpClientProvider.overrideWith((ref) => S1HttpClient.test(c, dio)),
          readingRecordProvider('100').overrideWithValue(null),
          threadOpenIntentProvider('100').overrideWithValue(
            ThreadOpenIntent.page(openPage),
          ),
          if (spyPinned != null)
            pinnedThreadsProvider.overrideWith(() => spyPinned),
        ],
      );
      return c;
    }

    setUp(() {
      clearRateLogSessionCacheForTest();
    });

    tearDown(() {
      container.dispose();
    });

    test(
      'benchmark: quote on page 3 completes in 1 parallel batch (2 requests) near 150 ms',
      () async {
        final adapter = _QuoteScanAdapter(
          pageLatency: const Duration(milliseconds: 150),
          quotePages: const {3},
        );
        container = buildContainer(adapter);
        final sub = container.listen(postProvider('100'), (_, __) {});
        addTearDown(sub.close);

        final initialState = await container.read(postProvider('100').future);
        expect(initialState.currentPage, 1);
        expect(initialState.totalPages, 10);

        adapter.requestedPages.clear();
        adapter.startedBatches.clear();
        adapter.maxObservedInFlight = 0;

        final sw = Stopwatch()..start();
        final result = await container
            .read(postProvider('100').notifier)
            .searchCrossPageQuotes(initialState.posts.first);
        sw.stop();

        expect(result.hasQuotes, isTrue);
        expect(result.firstQuote?.recoveredText, 'recovered from page 3');
        expect(result.firstQuote?.sourceAuthor, 'quoter_p3');
        // Must complete in 1 batch of 2 parallel requests (pages 2 and 3)
        expect(adapter.startedBatches, [
          [2, 3],
        ]);
        expect(adapter.requestedPages, unorderedEquals([2, 3]));
        expect(
          adapter.maxObservedInFlight,
          S1Constants.maxRequestsPerSecond,
        );
        // Should be close to 150 ms (well under 2 sequential pages = 300 ms
        // and far under 9 sequential pages = 1350 ms)
        expect(sw.elapsedMilliseconds, lessThan(290));
      },
    );

    test(
      'no-match scan on 10-page thread runs in 5 batches of 2 with concurrency 2',
      () async {
        final adapter = _QuoteScanAdapter(
          pageLatency: const Duration(milliseconds: 30),
        );
        container = buildContainer(adapter);
        final sub = container.listen(postProvider('100'), (_, __) {});
        addTearDown(sub.close);

        final initialState = await container.read(postProvider('100').future);
        adapter.requestedPages.clear();
        adapter.startedBatches.clear();
        adapter.maxObservedInFlight = 0;

        final result = await container
            .read(postProvider('100').notifier)
            .searchCrossPageQuotes(initialState.posts.first);

        expect(result.hasQuotes, isFalse);
        expect(adapter.maxObservedInFlight, S1Constants.maxRequestsPerSecond);
        expect(adapter.startedBatches, [
          [2, 3],
          [4, 5],
          [6, 7],
          [8, 9],
          [10],
        ]);
        expect(adapter.requestedPages, hasLength(9));
      },
    );

    test(
      'triggers 0 side effects on legacy v1 503 fallback and keeps UI state untouched',
      () async {
        final adapter = _QuoteScanAdapter(
          pageLatency: const Duration(milliseconds: 20),
          quotePages: const {3},
          failV4With503OnScanPages: true,
        );
        final spyPinned = _SpyPinnedThreadsNotifier([
          const PinnedThread(
            tid: '100',
            title: 'Test Multi-page Thread',
            pinnedAt: 1700000000,
            displayOrder: 0,
          ),
        ]);
        container = buildContainer(adapter, spyPinned: spyPinned);
        final sub = container.listen(postProvider('100'), (_, __) {});
        addTearDown(sub.close);

        final initialState = await container.read(postProvider('100').future);
        await pumpEventQueue();
        final stateBefore = container.read(postProvider('100')).asData!.value;
        final pinnedCallsAfterInitialLoad = spyPinned.markOpenedCalls;
        adapter.pageHtmlRequests.clear();

        final result = await container
            .read(postProvider('100').notifier)
            .searchCrossPageQuotes(initialState.posts.first);
        await pumpEventQueue();
        await pumpEventQueue();

        expect(result.hasQuotes, isTrue);
        expect(result.firstQuote?.recoveredText, 'recovered from page 3');
        // Zero HTML rate-log fallback requests during scan
        expect(adapter.pageHtmlRequests, isEmpty);
        // Zero pinnedThreadsProvider updates during scan
        expect(spyPinned.markOpenedCalls, pinnedCallsAfterInitialLoad);
        // Zero rate-log PID marks for scanned pages (200, 300)
        final rateNotifier =
            container.read(threadRateLogsProvider('100').notifier);
        expect(rateNotifier.isMarked('200'), isFalse);
        expect(rateNotifier.isMarked('300'), isFalse);
        // Visible UI state untouched
        final stateAfter = container.read(postProvider('100')).asData!.value;
        expect(identical(stateAfter, stateBefore), isTrue);
        expect(stateAfter.currentPage, 1);
      },
    );

    test(
      'scans pages after currentPage before earlier pages and respects 10-page cap',
      () async {
        final adapter = _QuoteScanAdapter(
          pageLatency: const Duration(milliseconds: 10),
          initialPage: 5,
          totalReplies: 599, // 15 pages, capped at 10
        );
        container = buildContainer(adapter, openPage: 5);
        final sub = container.listen(postProvider('100'), (_, __) {});
        addTearDown(sub.close);

        final initialState = await container.read(postProvider('100').future);
        expect(initialState.currentPage, 5);
        expect(initialState.totalPages, 15);
        adapter.startedBatches.clear();

        final result = await container
            .read(postProvider('100').notifier)
            .searchCrossPageQuotes(initialState.posts.first);

        expect(result.hasQuotes, isFalse);
        expect(adapter.startedBatches, [
          [6, 7],
          [8, 9],
          [10, 1],
          [2, 3],
          [4],
        ]);
      },
    );

    test(
      'when currentPage > 10, still caps candidate pages to 1..10',
      () async {
        final adapter = _QuoteScanAdapter(
          pageLatency: const Duration(milliseconds: 5),
          initialPage: 12,
          totalReplies: 599, // 15 pages
        );
        container = buildContainer(adapter, openPage: 12);
        final sub = container.listen(postProvider('100'), (_, __) {});
        addTearDown(sub.close);

        final initialState = await container.read(postProvider('100').future);
        adapter.startedBatches.clear();

        final result = await container
            .read(postProvider('100').notifier)
            .searchCrossPageQuotes(initialState.posts.first);

        expect(result.hasQuotes, isFalse);
        expect(adapter.startedBatches, [
          [1, 2],
          [3, 4],
          [5, 6],
          [7, 8],
          [9, 10],
        ]);
      },
    );

    test(
      'individual page error in batch does not abort sibling page match',
      () async {
        final adapter = _QuoteScanAdapter(
          pageLatency: const Duration(milliseconds: 10),
          failPages: const {2},
          quotePages: const {3},
        );
        container = buildContainer(adapter);
        final sub = container.listen(postProvider('100'), (_, __) {});
        addTearDown(sub.close);

        final initialState = await container.read(postProvider('100').future);
        adapter.startedBatches.clear();

        final result = await container
            .read(postProvider('100').notifier)
            .searchCrossPageQuotes(initialState.posts.first);

        expect(result.hasQuotes, isTrue);
        expect(result.firstQuote?.recoveredText, 'recovered from page 3');
        expect(adapter.startedBatches, [
          [2, 3],
        ]);
      },
    );

    test(
      'preserves page order within a batch even when later page responds first',
      () async {
        final adapter = _QuoteScanAdapter(
          perPageLatency: const {
            2: Duration(milliseconds: 80),
            3: Duration(milliseconds: 10),
          },
          quotePages: const {2, 3},
        );
        container = buildContainer(adapter);
        final sub = container.listen(postProvider('100'), (_, __) {});
        addTearDown(sub.close);

        final initialState = await container.read(postProvider('100').future);
        adapter.startedBatches.clear();

        final result = await container
            .read(postProvider('100').notifier)
            .searchCrossPageQuotes(initialState.posts.first);

        expect(result.hasQuotes, isTrue);
        expect(result.totalCount, 2);
        expect(result.firstQuote?.recoveredText, 'recovered from page 2');
        expect(result.firstQuote?.sourceAuthor, 'quoter_p2');
        expect(adapter.startedBatches, [
          [2, 3],
        ]);
      },
    );

    test(
      'stops scheduling new batches when notifier is unmounted mid-scan',
      () async {
        final batch1Started = Completer<void>();
        final adapter = _QuoteScanAdapter(
          pageLatency: const Duration(milliseconds: 80),
          onPageStarted: (page) {
            if (page == 2 && !batch1Started.isCompleted) {
              batch1Started.complete();
            }
          },
        );
        container = buildContainer(adapter);
        final sub = container.listen(postProvider('100'), (_, __) {});

        final initialState = await container.read(postProvider('100').future);
        adapter.startedBatches.clear();

        final searchFuture = container
            .read(postProvider('100').notifier)
            .searchCrossPageQuotes(initialState.posts.first);

        await batch1Started.future;
        sub.close();
        container.dispose();

        final result = await searchFuture;
        expect(result.hasQuotes, isFalse);
        // Only the in-flight first batch should have been launched; batch 2 ([4, 5]) must not start.
        expect(adapter.startedBatches, [
          [2, 3],
        ]);
      },
    );
  });
}
