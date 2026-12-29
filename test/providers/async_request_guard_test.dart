import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/models/favorite_item.dart';
import 'package:s1er/models/forum_search_query.dart';
import 'package:s1er/models/message_list_result.dart';
import 'package:s1er/models/notice_item.dart';
import 'package:s1er/models/pm_send_result.dart';
import 'package:s1er/models/private_message.dart';
import 'package:s1er/models/private_message_item.dart';
import 'package:s1er/models/search_result.dart';
import 'package:s1er/models/thread_list_query.dart';
import 'package:s1er/models/user.dart';
import 'package:s1er/models/user_space_item.dart';
import 'package:s1er/providers/api_service_provider.dart';
import 'package:s1er/providers/auth_provider.dart';
import 'package:s1er/providers/blacklist_provider.dart';
import 'package:s1er/providers/favorite_list_provider.dart';
import 'package:s1er/providers/notice_list_provider.dart';
import 'package:s1er/providers/pm_conversation_provider.dart';
import 'package:s1er/providers/pm_list_provider.dart';
import 'package:s1er/providers/post_provider.dart';
import 'package:s1er/providers/reading_history_provider.dart';
import 'package:s1er/providers/search_provider.dart';
import 'package:s1er/providers/settings_provider.dart';
import 'package:s1er/providers/thread_list_provider.dart';
import 'package:s1er/providers/unread_count_provider.dart';
import 'package:s1er/providers/user_space_provider.dart';
import 'package:s1er/services/api_service.dart';
import 'package:s1er/services/app_database.dart';
import 'package:s1er/services/app_local_data.dart';
import 'package:s1er/services/http_client.dart';

void main() {
  group('ThreadListNotifier request guard', () {
    late AppDatabase db;
    late AppLocalData local;
    late _FakeApiService api;
    late ProviderContainer container;

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      db = AppDatabase.forTesting(NativeDatabase.memory());
      local = AppLocalData(db);
      await local.load();
      api = _FakeApiService();
      container = ProviderContainer(
        overrides: [
          localDataProvider.overrideWithValue(local),
          apiServiceProvider.overrideWithValue(api),
        ],
      );
    });

    tearDown(() async {
      container.dispose();
      await local.flushPendingWrites();
      await db.close();
    });

    test('disposing during goToPage does not throw UnmountedRefException',
        () async {
      final sub = container.listen(threadListProvider('6'), (_, __) {});
      await container.read(threadListProvider('6').future);

      final page2 = Completer<Map<String, dynamic>>();
      api.onGetThreadListRaw = ({
        required String fid,
        required int page,
        String? typeId,
        required ThreadListQuery query,
      }) =>
          page2.future;

      final future =
          container.read(threadListProvider('6').notifier).goToPage(2);
      sub.close();
      await pumpEventQueue();

      page2.complete(_threadListPayload(page: 2));
      await expectLater(future, completes);
    });

    test('ignores slower earlier page when newer page completes first',
        () async {
      final sub = container.listen(threadListProvider('6'), (_, __) {});
      addTearDown(sub.close);
      await container.read(threadListProvider('6').future);

      final page2 = Completer<Map<String, dynamic>>();
      final page3 = Completer<Map<String, dynamic>>();
      api.onGetThreadListRaw = ({
        required String fid,
        required int page,
        String? typeId,
        required ThreadListQuery query,
      }) =>
          page == 2 ? page2.future : page3.future;

      final notifier = container.read(threadListProvider('6').notifier);
      final req2 = notifier.goToPage(2);
      final req3 = notifier.goToPage(3);

      page3.complete(_threadListPayload(page: 3));
      await req3;
      expect(
        container.read(threadListProvider('6')).asData!.value.currentPage,
        3,
      );

      page2.complete(_threadListPayload(page: 2));
      await req2;
      final state = container.read(threadListProvider('6')).asData!.value;
      expect(state.currentPage, 3);
      expect(state.threads.single.tid, 't3');
    });

    test('stale selectType failure does not roll back newer type selection',
        () async {
      final sub = container.listen(threadListProvider('6'), (_, __) {});
      addTearDown(sub.close);
      await container.read(threadListProvider('6').future);

      final type8 = Completer<Map<String, dynamic>>();
      final type9 = Completer<Map<String, dynamic>>();
      api.onGetThreadListRaw = ({
        required String fid,
        required int page,
        String? typeId,
        required ThreadListQuery query,
      }) =>
          typeId == '8' ? type8.future : type9.future;

      final notifier = container.read(threadListProvider('6').notifier);
      final req8 = notifier.selectType('8');
      final req9 = notifier.selectType('9');

      type9.complete(_threadListPayload(page: 1, typeId: '9'));
      await req9;

      type8.completeError(Exception('slow type 8 failed'));
      await req8;

      final state = container.read(threadListProvider('6')).asData!.value;
      expect(state.selectedTypeId, '9');
      expect(state.errorMessage, isNull);
    });
  });

  group('PostNotifier request guard', () {
    late _FakeApiService api;
    late ProviderContainer container;

    setUp(() {
      api = _FakeApiService();
      container = ProviderContainer(
        overrides: [
          apiServiceProvider.overrideWithValue(api),
          readingRecordProvider('100').overrideWithValue(null),
        ],
      );
    });

    tearDown(() => container.dispose());

    test('disposing during goToPage completes safely and returns false',
        () async {
      final sub = container.listen(postProvider('100'), (_, __) {});
      await container.read(postProvider('100').future);

      final page2 = Completer<Map<String, dynamic>>();
      api.onGetThreadDetail = ({
        required String tid,
        required int page,
        String? authorId,
      }) =>
          page2.future;

      final future = container.read(postProvider('100').notifier).goToPage(2);
      sub.close();
      await pumpEventQueue();

      page2.complete(_threadDetailPayload(page: 2));
      expect(await future, isFalse);
    });

    test('out-of-order goToPage keeps newer page and returns false for stale',
        () async {
      final sub = container.listen(postProvider('100'), (_, __) {});
      addTearDown(sub.close);
      await container.read(postProvider('100').future);

      final page2 = Completer<Map<String, dynamic>>();
      final page3 = Completer<Map<String, dynamic>>();
      api.onGetThreadDetail = ({
        required String tid,
        required int page,
        String? authorId,
      }) =>
          page == 2 ? page2.future : page3.future;

      final notifier = container.read(postProvider('100').notifier);
      final req2 = notifier.goToPage(2);
      final req3 = notifier.goToPage(3);

      page3.complete(_threadDetailPayload(page: 3));
      expect(await req3, isTrue);

      page2.complete(_threadDetailPayload(page: 2));
      expect(await req2, isFalse);

      expect(container.read(postProvider('100')).asData!.value.currentPage, 3);
    });

    test('stale restoreToFloor error does not roll back newer page', () async {
      final sub = container.listen(postProvider('100'), (_, __) {});
      addTearDown(sub.close);
      await container.read(postProvider('100').future);

      final page2 = Completer<Map<String, dynamic>>();
      final page3 = Completer<Map<String, dynamic>>();
      api.onGetThreadDetail = ({
        required String tid,
        required int page,
        String? authorId,
      }) =>
          page == 2 ? page2.future : page3.future;

      final notifier = container.read(postProvider('100').notifier);
      final restoreReq = notifier.restoreToFloor(page: 2, absoluteFloor: 45);
      final page3Req = notifier.goToPage(3);

      page3.complete(_threadDetailPayload(page: 3));
      expect(await page3Req, isTrue);

      page2.completeError(Exception('stale restore failed'));
      expect(await restoreReq, isFalse);
      expect(container.read(postProvider('100')).asData!.value.currentPage, 3);
    });

    test(
        'searchCrossPageQuotes stops loop when disposed without mutating state',
        () async {
      final sub = container.listen(postProvider('100'), (_, __) {});
      final initialState = await container.read(postProvider('100').future);

      final requested = <int>[];
      final page2 = Completer<Map<String, dynamic>>();
      api.onGetThreadDetail = ({
        required String tid,
        required int page,
        String? authorId,
      }) {
        requested.add(page);
        if (page == 2) return page2.future;
        return Future.value(_threadDetailPayload(page: page));
      };

      final future = container
          .read(postProvider('100').notifier)
          .searchCrossPageQuotes(initialState.posts.first);
      await pumpEventQueue();
      expect(requested, [2, 3]);

      sub.close();
      await pumpEventQueue();

      page2.complete(_threadDetailPayload(page: 2));
      final result = await future;
      // Stopped after first batch ([2, 3]) before requesting page 4.
      expect(requested, [2, 3]);
      expect(result.hasQuotes, isFalse);
    });
  });

  group('FavoriteListNotifier request guard', () {
    late _FakeApiService api;
    late ProviderContainer container;

    setUp(() {
      api = _FakeApiService();
      container = ProviderContainer(
        overrides: [
          apiServiceProvider.overrideWithValue(api),
          authStateProvider.overrideWith(
            () => _FixedAuthNotifier(
              AuthState(
                isLoggedIn: true,
                username: 'tester',
                user: User(uid: '42', username: 'tester'),
              ),
            ),
          ),
        ],
      );
    });

    tearDown(() => container.dispose());

    test('disposing during goToPage does not throw UnmountedRefException',
        () async {
      final sub = container.listen(
        favoriteListProvider(FavoriteSegment.all),
        (_, __) {},
      );
      await container.read(favoriteListProvider(FavoriteSegment.all).future);

      final page2 = Completer<FavoriteListResult>();
      api.onGetFavoriteList = ({
        required String uid,
        String? type,
        required int page,
      }) =>
          page2.future;

      final future = container
          .read(favoriteListProvider(FavoriteSegment.all).notifier)
          .goToPage(2);
      sub.close();
      await pumpEventQueue();

      page2.complete(_favoriteListResult(page: 2));
      await expectLater(future, completes);
    });

    test('out-of-order goToPage keeps newer page', () async {
      final sub = container.listen(
        favoriteListProvider(FavoriteSegment.all),
        (_, __) {},
      );
      addTearDown(sub.close);
      await container.read(favoriteListProvider(FavoriteSegment.all).future);

      final page2 = Completer<FavoriteListResult>();
      final page3 = Completer<FavoriteListResult>();
      api.onGetFavoriteList = ({
        required String uid,
        String? type,
        required int page,
      }) =>
          page == 2 ? page2.future : page3.future;

      final notifier =
          container.read(favoriteListProvider(FavoriteSegment.all).notifier);
      final req2 = notifier.goToPage(2);
      final req3 = notifier.goToPage(3);

      page3.complete(_favoriteListResult(page: 3));
      await req3;

      page2.complete(_favoriteListResult(page: 2));
      await req2;

      expect(
        container
            .read(favoriteListProvider(FavoriteSegment.all))
            .asData!
            .value
            .currentPage,
        3,
      );
    });

    test('removeItem returns result safely after disposal without throwing',
        () async {
      final sub = container.listen(
        favoriteListProvider(FavoriteSegment.all),
        (_, __) {},
      );
      final initial = await container
          .read(favoriteListProvider(FavoriteSegment.all).future);

      final removeCompleter = Completer<FavoriteMutationResult>();
      api.onRemoveFavorite =
          ({required String favid}) => removeCompleter.future;

      final future = container
          .read(favoriteListProvider(FavoriteSegment.all).notifier)
          .removeItem(initial.items.first);
      sub.close();
      await pumpEventQueue();

      removeCompleter.complete(const FavoriteMutationResult(error: 'failed'));
      expect(await future, isFalse);
    });

    test('failed removeItem does not overwrite a newer page', () async {
      final sub = container.listen(
        favoriteListProvider(FavoriteSegment.all),
        (_, __) {},
      );
      addTearDown(sub.close);
      final initial = await container
          .read(favoriteListProvider(FavoriteSegment.all).future);

      final removeCompleter = Completer<FavoriteMutationResult>();
      api.onRemoveFavorite =
          ({required String favid}) => removeCompleter.future;
      api.onGetFavoriteList = ({
        required String uid,
        String? type,
        required int page,
      }) async =>
          _favoriteListResult(page: page);

      final notifier =
          container.read(favoriteListProvider(FavoriteSegment.all).notifier);
      final removeFuture = notifier.removeItem(initial.items.first);
      await notifier.goToPage(2);

      removeCompleter.complete(const FavoriteMutationResult(error: 'failed'));
      expect(await removeFuture, isFalse);
      expect(
        container
            .read(favoriteListProvider(FavoriteSegment.all))
            .asData!
            .value
            .currentPage,
        2,
      );
    });
  });

  group('NoticeListNotifier request guard', () {
    late _FakeApiService api;
    late ProviderContainer container;

    setUp(() {
      api = _FakeApiService();
      container = ProviderContainer(
        overrides: [
          apiServiceProvider.overrideWithValue(api),
        ],
      );
    });

    tearDown(() => container.dispose());

    test('disposing during refresh skips unreadCountProvider update', () async {
      final sub = container.listen(noticeListProvider, (_, __) {});
      await container.read(noticeListProvider.future);

      final refreshCompleter = Completer<NoticeListResult>();
      api.onGetNoticeList = ({required NoticeFeed feed, required int page}) =>
          refreshCompleter.future;

      final future = container.read(noticeListProvider.notifier).refresh();
      sub.close();
      await pumpEventQueue();

      refreshCompleter.complete(
        NoticeListResult(
          items: [
            NoticeItem(
              id: 'n-late',
              authorUid: '2',
              authorName: 'bob',
              summary: 'reply',
              dateline: 1700000000,
              tid: '10',
              isNew: true,
            ),
          ],
          currentPage: 1,
          totalPages: 1,
        ),
      );
      await expectLater(future, completes);
      expect(container.read(unreadCountProvider).newmypost, 0);
    });

    test('cached feed switch invalidates earlier in-flight feed fetch',
        () async {
      final sub = container.listen(noticeListProvider, (_, __) {});
      addTearDown(sub.close);
      await container.read(noticeListProvider.future);

      final systemCompleter = Completer<NoticeListResult>();
      api.onGetNoticeList = ({required NoticeFeed feed, required int page}) =>
          systemCompleter.future;

      final notifier = container.read(noticeListProvider.notifier);
      final systemReq = notifier.selectFeed(NoticeFeed.system);

      // Immediately switch back to cached mypost feed while system is in flight.
      await notifier.selectFeed(NoticeFeed.mypost);
      expect(
        container.read(noticeListProvider).asData!.value.feed,
        NoticeFeed.mypost,
      );

      systemCompleter.complete(
        NoticeListResult(
          items: [
            NoticeItem(
              id: 'sys-1',
              authorUid: '0',
              authorName: 'sys',
              summary: 'system notice',
              dateline: 1700000000,
              tid: '',
            ),
          ],
          currentPage: 1,
          totalPages: 1,
        ),
      );
      await systemReq;

      final state = container.read(noticeListProvider).asData!.value;
      expect(state.feed, NoticeFeed.mypost);
    });
  });

  group('PmListNotifier request guard', () {
    late AppDatabase db;
    late AppLocalData local;
    late _FakeApiService api;
    late ProviderContainer container;

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      db = AppDatabase.forTesting(NativeDatabase.memory());
      local = AppLocalData(db);
      await local.load();
      api = _FakeApiService();
      container = ProviderContainer(
        overrides: [
          localDataProvider.overrideWithValue(local),
          apiServiceProvider.overrideWithValue(api),
        ],
      );
    });

    tearDown(() async {
      container.dispose();
      await local.flushPendingWrites();
      await db.close();
    });

    test('disposing during refresh skips blacklist read and state write',
        () async {
      final sub = container.listen(pmListProvider, (_, __) {});
      await container.read(pmListProvider.future);

      final completer = Completer<PmListResult>();
      api.onGetPmList = ({required int page}) => completer.future;

      final future = container.read(pmListProvider.notifier).refresh();
      sub.close();
      await pumpEventQueue();

      completer.complete(_pmListResult('late-msg'));
      await expectLater(future, completes);
    });

    test('out-of-order refresh retains newer response', () async {
      final sub = container.listen(pmListProvider, (_, __) {});
      addTearDown(sub.close);
      await container.read(pmListProvider.future);

      final first = Completer<PmListResult>();
      final second = Completer<PmListResult>();
      var call = 0;
      api.onGetPmList = ({required int page}) {
        call++;
        return call == 1 ? first.future : second.future;
      };

      final notifier = container.read(pmListProvider.notifier);
      final req1 = notifier.refresh();
      final req2 = notifier.refresh();

      second.complete(_pmListResult('newer'));
      await req2;

      first.complete(_pmListResult('older'));
      await req1;

      final state = container.read(pmListProvider).asData!.value;
      expect(state.items.single.preview, 'newer');
    });
  });

  group('PmConversationNotifier request guard', () {
    late _FakeApiService api;
    late ProviderContainer container;

    setUp(() {
      api = _FakeApiService();
      container = ProviderContainer(
        overrides: [
          apiServiceProvider.overrideWithValue(api),
          blacklistHasScopeProvider.overrideWith((ref, arg) => false),
          authStateProvider.overrideWith(
            () => _FixedAuthNotifier(
              AuthState(
                isLoggedIn: true,
                username: 'me',
                user: User(uid: '1', username: 'me'),
              ),
            ),
          ),
        ],
      );
    });

    tearDown(() => container.dispose());

    test('out-of-order goToPage keeps newer page', () async {
      final sub = container.listen(pmConversationProvider('2'), (_, __) {});
      addTearDown(sub.close);
      await container.read(pmConversationProvider('2').future);

      final page2 = Completer<PmConversationResult>();
      final page3 = Completer<PmConversationResult>();
      api.onGetPmConversation = ({required String touid, required int page}) =>
          page == 2 ? page2.future : page3.future;

      final notifier = container.read(pmConversationProvider('2').notifier);
      final req2 = notifier.goToPage(2);
      final req3 = notifier.goToPage(3);

      page3.complete(_pmConversationResult(page: 3));
      await req3;

      page2.complete(_pmConversationResult(page: 2));
      await req2;

      expect(
        container.read(pmConversationProvider('2')).asData!.value.currentPage,
        3,
      );
    });

    test('sendMessage returns result safely when disposed during send',
        () async {
      final sub = container.listen(pmConversationProvider('2'), (_, __) {});
      await container.read(pmConversationProvider('2').future);

      final sendCompleter = Completer<PmSendResult>();
      api.onSendPrivateMessage = ({
        required String touid,
        required String message,
      }) =>
          sendCompleter.future;

      final future = container
          .read(pmConversationProvider('2').notifier)
          .sendMessage('hello');
      sub.close();
      await pumpEventQueue();

      sendCompleter.complete(const PmSendResult.success(pmid: '99'));
      final result = await future;
      expect(result.isSuccess, isTrue);
      expect(result.pmid, '99');
    });

    test('sendMessage result is not suppressed by concurrent read token',
        () async {
      final sub = container.listen(pmConversationProvider('2'), (_, __) {});
      addTearDown(sub.close);
      await container.read(pmConversationProvider('2').future);

      final sendCompleter = Completer<PmSendResult>();
      api.onSendPrivateMessage = ({
        required String touid,
        required String message,
      }) =>
          sendCompleter.future;
      api.onGetPmConversation = ({
        required String touid,
        required int page,
      }) async =>
          _pmConversationResult(page: page);

      final notifier = container.read(pmConversationProvider('2').notifier);
      final sendFuture = notifier.sendMessage('hello');
      await notifier.goToPage(2);

      sendCompleter.complete(const PmSendResult.rejected('rate limited'));
      final result = await sendFuture;
      expect(result.isSuccess, isFalse);
      expect(result.message, 'rate limited');
      expect(
        container.read(pmConversationProvider('2')).asData!.value.sendError,
        'rate limited',
      );
    });
  });

  group('UserSpaceListNotifier request guard', () {
    late _FakeApiService api;
    late ProviderContainer container;

    setUp(() {
      api = _FakeApiService();
      container = ProviderContainer(
        overrides: [
          apiServiceProvider.overrideWithValue(api),
        ],
      );
    });

    tearDown(() => container.dispose());

    test('disposing during goToPage does not throw UnmountedRefException',
        () async {
      final sub = container.listen(
        userSpaceThreadsProvider(('42', false)),
        (_, __) {},
      );
      await container.read(userSpaceThreadsProvider(('42', false)).future);

      final page2 = Completer<UserSpaceListResult>();
      api.onGetUserSpaceList = ({
        required String uid,
        required String type,
        required int page,
      }) =>
          page2.future;

      final future = container
          .read(userSpaceThreadsProvider(('42', false)).notifier)
          .goToPage(2);
      sub.close();
      await pumpEventQueue();

      page2.complete(_userSpaceResult(page: 2));
      await expectLater(future, completes);
    });

    test('out-of-order goToPage keeps newer page', () async {
      final sub = container.listen(
        userSpaceRepliesProvider(('42', false)),
        (_, __) {},
      );
      addTearDown(sub.close);
      await container.read(userSpaceRepliesProvider(('42', false)).future);

      final page2 = Completer<UserSpaceListResult>();
      final page3 = Completer<UserSpaceListResult>();
      api.onGetUserSpaceList = ({
        required String uid,
        required String type,
        required int page,
      }) =>
          page == 2 ? page2.future : page3.future;

      final notifier =
          container.read(userSpaceRepliesProvider(('42', false)).notifier);
      final req2 = notifier.goToPage(2);
      final req3 = notifier.goToPage(3);

      page3.complete(_userSpaceResult(page: 3));
      await req3;

      page2.complete(_userSpaceResult(page: 2));
      await req2;

      expect(
        container
            .read(userSpaceRepliesProvider(('42', false)))
            .asData!
            .value
            .page,
        3,
      );
    });
  });

  group('SearchNotifier request guard', () {
    late _FakeApiService api;
    late ProviderContainer container;

    setUp(() {
      api = _FakeApiService();
      container = ProviderContainer(
        overrides: [
          apiServiceProvider.overrideWithValue(api),
        ],
      );
    });

    tearDown(() => container.dispose());

    test('disposing during submit does not throw UnmountedRefException',
        () async {
      final sub = container.listen(searchProvider, (_, __) {});

      final searchCompleter = Completer<ForumSearchPage>();
      api.onSearchForum = ({
        required ForumSearchQuery query,
        required int page,
        String? pageHref,
      }) =>
          searchCompleter.future;

      final future = container.read(searchProvider.notifier).submit('switch');
      sub.close();
      await pumpEventQueue();

      searchCompleter.complete(const ForumSearchPage(hits: [], count: 0));
      await expectLater(future, completes);
    });

    test('setType invalidates in-flight forum search and discards late result',
        () async {
      final sub = container.listen(searchProvider, (_, __) {});
      addTearDown(sub.close);

      final searchCompleter = Completer<ForumSearchPage>();
      api.onSearchForum = ({
        required ForumSearchQuery query,
        required int page,
        String? pageHref,
      }) =>
          searchCompleter.future;

      final notifier = container.read(searchProvider.notifier);
      final req = notifier.submit('switch');

      notifier.setType(SearchType.user);
      expect(container.read(searchProvider).type, SearchType.user);

      searchCompleter.complete(
        const ForumSearchPage(
          hits: [
            ForumSearchHit(
              tid: '100',
              title: 'stale hit',
              forumName: 'test',
              author: 'alice',
              dateline: '2026-7-1',
            ),
          ],
          count: 1,
        ),
      );
      await req;

      final state = container.read(searchProvider);
      expect(state.type, SearchType.user);
      expect(state.forumHits, isEmpty);
      expect(state.hasSearched, isFalse);
      expect(state.cooldownRemainingSeconds, 0);
    });

    test('setType invalidates in-flight goToPage error rollback', () async {
      final sub = container.listen(searchProvider, (_, __) {});
      addTearDown(sub.close);

      final page2Completer = Completer<ForumSearchPage>();
      api.onSearchForum = ({
        required ForumSearchQuery query,
        required int page,
        String? pageHref,
      }) {
        if (page == 1) {
          return Future.value(
            const ForumSearchPage(
              hits: [
                ForumSearchHit(
                  tid: '100',
                  title: 'page 1',
                  forumName: 'test',
                  author: 'alice',
                  dateline: '2026-7-1',
                ),
              ],
              count: 2,
              currentPage: 1,
              totalPages: 2,
              pageHref: 'search.php?mod=forum&page=',
            ),
          );
        }
        return page2Completer.future;
      };

      final notifier = container.read(searchProvider.notifier);
      await notifier.submit('switch');
      final page2Future = notifier.goToPage(2);

      notifier.setType(SearchType.user);

      page2Completer.completeError(Exception('stale page 2 error'));
      final outcome = await page2Future;
      expect(outcome, isA<SearchGoToPageSuccess>());
      final state = container.read(searchProvider);
      expect(state.type, SearchType.user);
      expect(state.forumHits, isEmpty);
    });
  });
}

class _FixedAuthNotifier extends AuthNotifier {
  _FixedAuthNotifier(this._fixed);

  final AuthState _fixed;

  @override
  AuthState build() => _fixed;
}

class _FakeApiService extends ApiService {
  _FakeApiService() : super(S1HttpClient.test(ProviderContainer(), Dio()));

  Future<Map<String, dynamic>> Function({
    required String fid,
    required int page,
    String? typeId,
    required ThreadListQuery query,
  })? onGetThreadListRaw;

  Future<Map<String, dynamic>> Function({
    required String tid,
    required int page,
    String? authorId,
  })? onGetThreadDetail;

  Future<FavoriteListResult> Function({
    required String uid,
    String? type,
    required int page,
  })? onGetFavoriteList;

  Future<FavoriteMutationResult> Function({required String favid})?
      onRemoveFavorite;

  Future<NoticeListResult> Function({
    required NoticeFeed feed,
    required int page,
  })? onGetNoticeList;

  Future<PmListResult> Function({required int page})? onGetPmList;

  Future<PmConversationResult> Function({
    required String touid,
    required int page,
  })? onGetPmConversation;

  Future<PmSendResult> Function({
    required String touid,
    required String message,
  })? onSendPrivateMessage;

  Future<UserSpaceListResult> Function({
    required String uid,
    required String type,
    required int page,
  })? onGetUserSpaceList;

  Future<ForumSearchPage> Function({
    required ForumSearchQuery query,
    required int page,
    String? pageHref,
  })? onSearchForum;

  @override
  Future<Map<String, dynamic>> getThreadListRaw(
    String fid, {
    int page = 1,
    String? typeId,
    ThreadListQuery query = ThreadListQuery.defaults,
  }) {
    if (onGetThreadListRaw != null) {
      return onGetThreadListRaw!(
        fid: fid,
        page: page,
        typeId: typeId,
        query: query,
      );
    }
    return Future.value(_threadListPayload(page: page, typeId: typeId));
  }

  @override
  Future<Map<String, dynamic>> getThreadDetail(
    String tid, {
    int page = 1,
    String? authorId,
  }) {
    if (onGetThreadDetail != null) {
      return onGetThreadDetail!(tid: tid, page: page, authorId: authorId);
    }
    return Future.value(_threadDetailPayload(page: page));
  }

  @override
  Future<FavoriteListResult> getFavoriteList({
    required String uid,
    String? type,
    int page = 1,
  }) {
    if (onGetFavoriteList != null) {
      return onGetFavoriteList!(uid: uid, type: type, page: page);
    }
    return Future.value(_favoriteListResult(page: page));
  }

  @override
  Future<FavoriteMutationResult> removeFavorite({required String favid}) {
    if (onRemoveFavorite != null) {
      return onRemoveFavorite!(favid: favid);
    }
    return Future.value(FavoriteMutationResult(favid: favid));
  }

  @override
  Future<NoticeListResult> getNoticeList({
    NoticeFeed feed = NoticeFeed.mypost,
    int page = 1,
  }) {
    if (onGetNoticeList != null) {
      return onGetNoticeList!(feed: feed, page: page);
    }
    return Future.value(
      NoticeListResult(
        items: [
          NoticeItem(
            id: '${feed.name}-$page',
            authorUid: '2',
            authorName: 'alice',
            summary: 'notice $page',
            dateline: 1700000000,
            tid: '10',
          ),
        ],
        currentPage: page,
        totalPages: 3,
      ),
    );
  }

  @override
  Future<PmListResult> getPmList({int page = 1}) {
    if (onGetPmList != null) {
      return onGetPmList!(page: page);
    }
    return Future.value(_pmListResult('initial'));
  }

  @override
  Future<PmConversationResult> getPmConversation(
    String touid, {
    int page = 1,
  }) {
    if (onGetPmConversation != null) {
      return onGetPmConversation!(touid: touid, page: page);
    }
    return Future.value(_pmConversationResult(page: page));
  }

  @override
  Future<PmSendResult> sendPrivateMessage({
    required String touid,
    required String message,
  }) {
    if (onSendPrivateMessage != null) {
      return onSendPrivateMessage!(touid: touid, message: message);
    }
    return Future.value(const PmSendResult.success(pmid: '1'));
  }

  @override
  Future<UserSpaceListResult> getUserSpaceList({
    required String uid,
    required String type,
    int page = 1,
  }) {
    if (onGetUserSpaceList != null) {
      return onGetUserSpaceList!(uid: uid, type: type, page: page);
    }
    return Future.value(_userSpaceResult(page: page));
  }

  @override
  Future<ForumSearchPage> searchForum({
    required ForumSearchQuery query,
    int page = 1,
    String? pageHref,
  }) {
    if (onSearchForum != null) {
      return onSearchForum!(query: query, page: page, pageHref: pageHref);
    }
    return Future.value(const ForumSearchPage());
  }
}

Map<String, dynamic> _threadListPayload({required int page, String? typeId}) {
  return {
    'Variables': {
      'forum': {'fid': '6', 'name': 'Test Forum', 'threads': '150'},
      'threadcount': '150',
      'tpp': '50',
      'forum_threadlist': [
        {
          'tid': 't$page',
          'subject': 'Thread $page',
          'author': 'user',
          'authorid': '1',
          'dbdateline': '1700000000',
          'views': '1',
          'replies': '0',
          'typeid': typeId ?? '8',
        },
      ],
      'threadtypes': {
        'types': {'8': '动画', '9': '漫画'},
      },
    },
  };
}

Map<String, dynamic> _threadDetailPayload({required int page}) {
  return {
    'Version': '4',
    'Variables': {
      'ppp': '40',
      'thread': {
        'subject': 'Test Thread',
        'fid': '4',
        'replies': '159',
        'allowreply': '1',
      },
      'postlist': [
        {
          'pid': 'p$page',
          'author': 'user',
          'authorid': '1',
          'message': 'body $page',
          'dateline': '1700000000',
          'floor': '$page',
        },
      ],
    },
  };
}

FavoriteListResult _favoriteListResult({required int page}) {
  return FavoriteListResult(
    items: [
      FavoriteItem(
        favid: 'fav-$page',
        type: FavoriteType.thread,
        id: 'tid-$page',
        title: 'Fav $page',
        dateline: 1700000000,
      ),
    ],
    currentPage: page,
    totalPages: 3,
  );
}

PmListResult _pmListResult(String preview) {
  return PmListResult(
    items: [
      PrivateMessageItem(
        touid: '2',
        partnerName: 'bob',
        preview: preview,
        dateline: 1700000000,
        isOutgoing: false,
      ),
    ],
    currentPage: 1,
    totalPages: 1,
  );
}

PmConversationResult _pmConversationResult({required int page}) {
  return PmConversationResult(
    items: [
      PrivateMessage(
        id: 'pm-$page',
        authorId: '2',
        authorName: 'bob',
        message: 'msg $page',
        dateline: 1700000000,
        isOutgoing: false,
      ),
    ],
    currentPage: page,
    totalPages: 3,
  );
}

UserSpaceListResult _userSpaceResult({required int page}) {
  return UserSpaceListResult(
    items: [
      UserSpaceItem(
        tid: 'tid-$page',
        subject: 'Subject $page',
        dateline: 1700000000,
      ),
    ],
    totalPages: 3,
  );
}
