import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:s1er/models/open_scroll_target.dart';
import 'package:s1er/models/post.dart';
import 'package:s1er/models/rate_log.dart';
import 'package:s1er/models/thread.dart';
import 'package:s1er/models/user.dart';
import 'package:s1er/providers/auth_provider.dart';
import 'package:s1er/providers/forum_name_provider.dart';
import 'package:s1er/providers/post_provider.dart';
import 'package:s1er/providers/settings_provider.dart';
import 'package:s1er/providers/thread_list_provider.dart';
import 'package:s1er/providers/thread_rate_logs_provider.dart';
import 'package:s1er/screens/forum_list_screen.dart';
import 'package:s1er/screens/thread_detail_screen.dart';
import 'package:s1er/screens/thread_route_screen.dart';
import 'package:s1er/services/app_local_data.dart';
import 'package:s1er/theme/app_theme.dart';
import 'package:s1er/utils/thread_navigation.dart';
import 'package:s1er/widgets/forum_split_pane_divider.dart';
import 'package:s1er/widgets/thread_card.dart';
import 'package:s1er/widgets/thread_locate_skeleton.dart';

import '../helpers/test_local_data.dart';

class _GuestAuthNotifier extends AuthNotifier {
  @override
  AuthState build() {
    return AuthState(
      isLoggedIn: false,
      username: null,
      user: User(uid: '', username: ''),
    );
  }
}

class _FakePostNotifier extends PostNotifier {
  _FakePostNotifier(
    super.tid, {
    this.fid,
    this.openScrollTarget,
    List<Post>? posts,
  }) : posts = posts ??
            [
              Post(
                pid: '1',
                author: '用户',
                authorId: '1',
                message: '楼层正文',
                dateline: 1700000000,
                floor: 1,
              ),
            ];

  final String? fid;
  final OpenScrollTarget? openScrollTarget;
  final List<Post> posts;

  @override
  Future<PostListState> build() async {
    return PostListState(
      posts: posts,
      currentPage: 1,
      totalPages: 1,
      perPage: 10,
      totalReplies: 0,
      threadSubject: '测试主题',
      threadFid: fid,
      openScrollTarget: openScrollTarget,
    );
  }
}

class _FakeThreadListNotifier extends ThreadListNotifier {
  _FakeThreadListNotifier(super.fid);

  @override
  Future<ThreadListState> build() async {
    return ThreadListState(
      threads: [
        Thread(
          tid: '100',
          subject: '测试主题',
          author: '用户',
          authorId: '1',
          dateline: 1700000000,
          views: 0,
          replies: 0,
          fid: fid,
        ),
      ],
      sourceThreads: const [],
      forumName: '游戏论坛',
    );
  }
}

class _TestThreadRateLogsNotifier extends ThreadRateLogsNotifier {
  _TestThreadRateLogsNotifier(super.tid);

  @override
  Map<String, PostRateLog> build() => const {};
}

List<Override> _providerOverrides(
  AppLocalData local, {
  String? fid,
  OpenScrollTarget? openScrollTarget,
  List<Post>? posts,
}) {
  return [
    localDataProvider.overrideWithValue(local),
    settingsProvider.overrideWith(
      () => SettingsNotifier(
        initial: const AppSettings(
          showImages: false,
          recordReadingHistory: false,
        ),
      ),
    ),
    authStateProvider.overrideWith(_GuestAuthNotifier.new),
    threadRateLogsProvider('100')
        .overrideWith(() => _TestThreadRateLogsNotifier('100')),
    postProvider('100').overrideWith(
      () => _FakePostNotifier(
        '100',
        fid: fid,
        openScrollTarget: openScrollTarget,
        posts: posts,
      ),
    ),
    threadListProvider('4').overrideWith(() => _FakeThreadListNotifier('4')),
    fidToForumNameMapProvider.overrideWithValue(const {'4': '游戏论坛'}),
  ];
}

/// 等 [postProvider] 已有数据后才挂载详情页，复现新 State 初始即面对已加载数据。
class _MountDetailWhenLoaded extends ConsumerWidget {
  const _MountDetailWhenLoaded();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final posts = ref.watch(postProvider('100'));
    if (!posts.hasValue) return const Scaffold(body: SizedBox.shrink());
    return const ThreadDetailScreen(tid: '100');
  }
}

Future<GoRouter> _pumpRouteScreen(
  WidgetTester tester, {
  required Size size,
  required String? fid,
  OpenScrollTarget? openScrollTarget,
  List<Post>? posts,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final (db, local) = await openTestLocalData();
  addTearDown(db.close);
  await local.ensureReadingHistoryLoaded();

  final router = GoRouter(
    initialLocation: '/thread/100',
    routes: [
      GoRoute(
        path: '/thread/:tid',
        pageBuilder: (context, state) {
          final tid = state.pathParameters['tid']!;
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: ThreadRouteScreen(
              tid: tid,
              intent: ThreadRouteCodec.intentFromUri(state.uri, tid: tid),
              fidHint:
                  state.uri.queryParameters[ThreadRouteCodec.threadFidQuery],
            ),
          );
        },
      ),
      GoRoute(
        path: '/forum/:fid',
        builder: (context, state) => ForumListScreen(
          fid: state.pathParameters['fid']!,
        ),
      ),
      GoRoute(
        path: '/',
        builder: (context, state) => const Scaffold(body: SizedBox()),
      ),
    ],
  );

  await tester.pumpWidget(
    ProviderScope(
      overrides: _providerOverrides(
        local,
        fid: fid,
        openScrollTarget: openScrollTarget,
        posts: posts,
      ),
      child: MaterialApp.router(
        theme: AppTheme.lightTheme('purple'),
        routerConfig: router,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return router;
}

Future<void> _pumpDetailWhenLoaded(
  WidgetTester tester, {
  String? fid = '4',
  required OpenScrollTarget openScrollTarget,
  List<Post>? posts,
}) async {
  tester.view.physicalSize = const Size(800, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final (db, local) = await openTestLocalData();
  addTearDown(db.close);
  await local.ensureReadingHistoryLoaded();

  final router = GoRouter(
    initialLocation: '/thread/100',
    routes: [
      GoRoute(
        path: '/thread/:tid',
        builder: (context, state) => const _MountDetailWhenLoaded(),
      ),
      GoRoute(
        path: '/login',
        builder: (context, state) => const Scaffold(body: SizedBox()),
      ),
    ],
  );

  await tester.pumpWidget(
    ProviderScope(
      overrides: _providerOverrides(
        local,
        fid: fid,
        openScrollTarget: openScrollTarget,
        posts: posts,
      ),
      child: MaterialApp.router(
        theme: AppTheme.lightTheme('purple'),
        routerConfig: router,
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('wide direct thread entry shows forum split view',
      (tester) async {
    await _pumpRouteScreen(tester, size: const Size(1400, 900), fid: '4');

    expect(find.byType(ForumSplitPaneDivider), findsOneWidget);
    expect(find.byType(ForumListScreen), findsOneWidget);
    expect(find.byType(ThreadDetailScreen), findsOneWidget);
    expect(find.text('楼层正文'), findsOneWidget);
    expect(find.byTooltip('刷新主题列表'), findsOneWidget);
  });

  testWidgets(
      'wide direct entry without fid resolves split and consumes '
      'openScrollTarget', (tester) async {
    await _pumpRouteScreen(
      tester,
      size: const Size(1440, 900),
      fid: '4',
      openScrollTarget: const ScrollToFloor(1),
    );

    expect(find.byType(ForumSplitPaneDivider), findsOneWidget);
    expect(find.byType(ForumListScreen), findsOneWidget);
    expect(find.byType(ThreadDetailScreen), findsOneWidget);
    expect(find.byType(ThreadLocateSkeleton), findsNothing);
    expect(find.text('楼层正文'), findsOneWidget);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ThreadDetailScreen)),
    );
    expect(
      container.read(postProvider('100')).asData?.value.openScrollTarget,
      isNull,
    );
  });

  testWidgets('wide entry without resolved forum fid stays single pane',
      (tester) async {
    await _pumpRouteScreen(tester, size: const Size(1400, 900), fid: null);

    expect(find.byType(ForumSplitPaneDivider), findsNothing);
    expect(find.byType(ForumListScreen), findsNothing);
    expect(find.byType(ThreadDetailScreen), findsOneWidget);
  });

  testWidgets('split view exposes a close button that returns to the list',
      (tester) async {
    final router =
        await _pumpRouteScreen(tester, size: const Size(1400, 900), fid: '4');

    expect(find.byTooltip('收起帖子，返回主题列表'), findsOneWidget);

    await tester.tap(find.byTooltip('收起帖子，返回主题列表'));
    await tester.pumpAndSettle();

    expect(router.state.uri.path, '/forum/4');
    expect(find.byType(ForumSplitPaneDivider), findsNothing);
  });

  testWidgets('compact width keeps single-pane thread detail', (tester) async {
    await _pumpRouteScreen(tester, size: const Size(800, 1200), fid: '4');

    expect(find.byType(ForumSplitPaneDivider), findsNothing);
    expect(find.byType(ForumListScreen), findsNothing);
    expect(find.byType(ThreadDetailScreen), findsOneWidget);
  });

  testWidgets('selecting a thread in the split keeps the thread route',
      (tester) async {
    final router =
        await _pumpRouteScreen(tester, size: const Size(1400, 900), fid: '4');

    await tester.tap(find.byType(ThreadCard).first);
    await tester.pumpAndSettle();

    expect(find.byType(ForumSplitPaneDivider), findsOneWidget);
    expect(router.state.uri.path, '/thread/100');
    expect(
      router.state.uri.queryParameters[ThreadRouteCodec.threadFidQuery],
      '4',
    );
  });

  testWidgets(
      'detail mounted with loaded posts consumes pending openScrollTarget',
      (tester) async {
    await _pumpDetailWhenLoaded(
      tester,
      openScrollTarget: const ScrollToFloor(1),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ThreadLocateSkeleton), findsNothing);
    expect(find.text('楼层正文'), findsOneWidget);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ThreadDetailScreen)),
    );
    expect(
      container.read(postProvider('100')).asData?.value.openScrollTarget,
      isNull,
    );
  });

  testWidgets(
      'locate overlay falls back to revealing content after timeout',
      (tester) async {
    // 空楼层页让 ScrollToFloor 定位始终失败且不会提前成功，
    // 只能由 2 秒兜底计时（或重试耗尽）移除覆盖层。
    await _pumpDetailWhenLoaded(
      tester,
      openScrollTarget: const ScrollToFloor(1),
      posts: const [],
    );

    await tester.pump();
    await tester.pump();
    expect(find.byType(ThreadLocateSkeleton), findsOneWidget);

    // 未到 2 秒且重试未耗尽前仍在占位。
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(ThreadLocateSkeleton), findsOneWidget);

    // 超过兜底超时后自动揭示内容。
    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(ThreadLocateSkeleton), findsNothing);
    expect(find.text('暂无回复'), findsOneWidget);
  });
}
