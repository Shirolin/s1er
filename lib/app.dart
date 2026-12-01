import 'dart:async';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:talker_flutter/talker_flutter.dart';
import 'config/constants.dart';
import 'config/resource_domains.dart';
import 'models/edit_post_route_extra.dart';
import 'providers/reading_history_coordinator.dart';
import 'providers/pinned_reply_sync_coordinator.dart';
import 'providers/settings_provider.dart';
import 'providers/update_check_provider.dart';
import 'providers/whats_new_provider.dart';
import 'screens/home_screen.dart';
import 'screens/login_screen.dart';
import 'screens/forum_list_screen.dart';
import 'screens/thread_route_screen.dart';
import 'screens/compose_screen.dart';
import 'screens/profile_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/reading_history_screen.dart';
import 'screens/blacklist_screen.dart';
import 'screens/hidden_forums_screen.dart';
import 'screens/favorites_screen.dart';
import 'screens/friends_screen.dart';
import 'screens/dark_room_screen.dart';
import 'screens/image_viewer_screen.dart';
import 'screens/user_space_screen.dart';
import 'screens/pm_conversation_screen.dart';
import 'services/esa_verification_coordinator.dart';
import 'services/font_import_service.dart';
import 'services/frame_timing_service.dart';
import 'services/talker.dart';
import 'theme/app_theme.dart';
import 'theme/s1_text_scaler.dart';
import 'utils/app_messenger.dart';
import 'utils/esa_challenge.dart';
import 'utils/s1_snack_bar.dart';
import 'utils/thread_navigation.dart';
import 'widgets/esa_verification_dialog.dart';
import 'widgets/s1_bottom_overlay_style.dart';
import 'widgets/s1_desktop_window_frame.dart';
import 'widgets/thread_open_intent_scope.dart';
import 'widgets/update_prompt_host.dart';
import 'widgets/whats_new_prompt_host.dart';

ImageViewerScreen? _parseImageViewerRoute(GoRouterState state) {
  Map<String, dynamic>? args;
  if (state.extra is Map<String, dynamic>) {
    args = state.extra! as Map<String, dynamic>;
  }

  final urlFromQuery = state.uri.queryParameters['url'];
  final fullFromQuery = state.uri.queryParameters['fullUrl'];
  final imageUrl =
      args?['imageUrl'] as String? ?? fullFromQuery ?? urlFromQuery;
  if (imageUrl == null || imageUrl.isEmpty) return null;

  final typeStr =
      state.uri.queryParameters['type'] ?? args?['resourceType']?.toString();
  ResourceType resourceType = ResourceType.publicAsset;
  if (typeStr != null) {
    resourceType = ResourceType.values.firstWhere(
      (t) => t.name == typeStr,
      orElse: () => ResourceType.publicAsset,
    );
  } else if (args?['resourceType'] is ResourceType) {
    resourceType = args!['resourceType'] as ResourceType;
  }

  return ImageViewerScreen(
    imageUrl: imageUrl,
    imageBytes: args?['imageBytes'] as Uint8List?,
    resourceType: resourceType,
  );
}

final rootNavigatorKey = GlobalKey<NavigatorState>();

final _router = GoRouter(
  navigatorKey: rootNavigatorKey,
  initialLocation: '/',
  routes: [
    GoRoute(path: '/', builder: (context, state) => const HomeScreen()),
    GoRoute(
      path: '/forum/:fid',
      pageBuilder: (context, state) {
        final fid = state.pathParameters['fid']!;
        return NoTransitionPage<void>(
          // 使用 go_router 的 pageKey：同 path 改 query 时保持稳定（不 remount），
          // push 多份同 fid/tid 时也唯一，避免 Navigator 重复 key 断言。
          key: state.pageKey,
          child: ForumListScreen(
            fid: fid,
            selectedThreadId:
                state.uri.queryParameters[ThreadRouteCodec.forumThreadIdQuery],
            selectedThreadIntent:
                ThreadRouteCodec.forumIntentFromUri(state.uri),
          ),
        );
      },
    ),
    GoRoute(
      path: '/thread/:tid',
      pageBuilder: (context, state) {
        final tid = state.pathParameters['tid']!;
        final intent = ThreadRouteCodec.intentFromUri(state.uri, tid: tid);
        final fidHint =
            state.uri.queryParameters[ThreadRouteCodec.threadFidQuery];
        return NoTransitionPage<void>(
          key: state.pageKey,
          child: ThreadOpenIntentScope(
            tid: tid,
            intent: intent,
            child: ThreadRouteScreen(
              tid: tid,
              intent: intent,
              fidHint: fidHint,
            ),
          ),
        );
      },
    ),
    GoRoute(path: '/login', builder: (context, state) => const LoginScreen()),
    GoRoute(
      path: '/pm/:touid',
      builder: (context, state) => PmConversationScreen(
        touid: state.pathParameters['touid']!,
        partnerName: state.uri.queryParameters['name'],
      ),
    ),
    GoRoute(
      path: '/compose',
      builder: (context, state) => ComposeScreen(
        tid: state.uri.queryParameters['tid'],
        fid: state.uri.queryParameters['fid'],
        quoteSnapshotId: state.uri.queryParameters['quoteSnapshotId'] ??
            state.uri.queryParameters['draftId'],
        reppost: state.uri.queryParameters['reppost'],
        subject: state.uri.queryParameters['subject'],
      ),
    ),
    GoRoute(
      path: '/thread/:tid/post/:pid/edit',
      builder: (context, state) {
        final extra = state.extra;
        final seedUrls = extra is EditPostRouteExtra
            ? extra.attachImageUrls
            : const <String, String>{};
        return ComposeScreen(
          tid: state.pathParameters['tid'],
          fid: state.uri.queryParameters['fid'],
          subject: state.uri.queryParameters['subject'],
          editPid: state.pathParameters['pid'],
          editPage: int.tryParse(state.uri.queryParameters['page'] ?? ''),
          editIsFirst: state.uri.queryParameters['first'] == '1',
          editAttachImageUrls: seedUrls,
        );
      },
    ),
    GoRoute(
      path: '/forum/:fid/new-thread',
      builder: (context, state) => ComposeScreen(
        fid: state.pathParameters['fid'],
        newThread: true,
      ),
    ),
    GoRoute(
      path: '/profile',
      builder: (context, state) => const ProfileScreen(),
    ),
    GoRoute(
      path: '/settings',
      builder: (context, state) => const SettingsScreen(),
    ),
    GoRoute(
      path: '/reading-history',
      builder: (context, state) => const ReadingHistoryScreen(),
    ),
    GoRoute(
      path: '/blacklist',
      builder: (context, state) => const BlacklistScreen(),
    ),
    GoRoute(
      path: '/hidden-forums',
      builder: (context, state) => const HiddenForumsScreen(),
    ),
    GoRoute(
      path: '/favorites',
      builder: (context, state) => FavoritesScreen(
        initialSegment: state.uri.queryParameters['segment'],
      ),
    ),
    GoRoute(
      path: '/friends',
      builder: (context, state) => const FriendsScreen(),
    ),
    GoRoute(
      path: '/dark-room',
      builder: (context, state) => const DarkRoomScreen(),
    ),
    GoRoute(
      path: '/user-space/:uid',
      builder: (context, state) => UserSpaceScreen(
        uid: state.pathParameters['uid']!,
        username: state.uri.queryParameters['username'],
        initialTab: int.tryParse(state.uri.queryParameters['tab'] ?? '') ?? 0,
        isSelf: state.uri.queryParameters['self'] == '1',
      ),
    ),
    GoRoute(
      path: '/image-viewer',
      builder: (context, state) {
        final screen = _parseImageViewerRoute(state);
        if (screen != null) return screen;
        return Scaffold(
          appBar: AppBar(elevation: 0, title: const Text('图片')),
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('无法加载图片'),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => context.pop(),
                  child: const Text('返回'),
                ),
              ],
            ),
          ),
        );
      },
    ),
  ],
);

class S1App extends ConsumerStatefulWidget {
  const S1App({super.key});

  @override
  ConsumerState<S1App> createState() => _S1AppState();
}

class _S1AppState extends ConsumerState<S1App> with WidgetsBindingObserver {
  EsaVerificationCoordinator? _esaCoordinator;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final esaCoordinator = ref.read(esaVerificationCoordinatorProvider);
    esaCoordinator.registerHandler(_handleEsaVerification);
    _esaCoordinator = esaCoordinator;
    // 掉帧日志带上当前路由：一条 [frame-timing] 告警即可归属到页面，
    // 不必再靠时间戳比对其它日志。路由尚未初始化时退化为 `-`。
    FrameTimingService.instance.routeResolver = () {
      final config = _router.routerDelegate.currentConfiguration;
      return config.isEmpty ? '-' : config.uri.toString();
    };
  }

  Future<List<Cookie>?> _handleEsaVerification(Uri targetUri) async {
    final navContext = rootNavigatorKey.currentContext;
    if (navContext == null || !navContext.mounted) return null;
    final verificationUri =
        Uri.tryParse(EsaChallengeDetector.verificationUrl) ?? targetUri;
    final cookies = await showEsaVerificationDialog(
      navContext,
      targetUri: verificationUri,
      isEsaCookieName: EsaChallengeDetector.isEsaCookieName,
    );
    if (cookies != null &&
        EsaChallengeDetector.filterEsaCookies(cookies).isNotEmpty) {
      S1SnackBar.showMessenger(
        s1MessengerKey.currentState,
        message: '安全验证已通过，正在加载内容',
        feedback: S1SnackBarFeedback.success,
        duration: const Duration(seconds: 2),
      );
    }
    return cookies;
  }

  @override
  void dispose() {
    _esaCoordinator?.unregisterHandler(_handleEsaVerification);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(ref.read(localDataProvider).flushPendingWrites());
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(readingHistoryCoordinatorProvider);
    ref.watch(updateCheckCoordinatorProvider);
    ref.watch(whatsNewCoordinatorProvider);
    ref.watch(pinnedReplySyncCoordinatorProvider);

    final themeModeStr = ref.watch(settingsProvider.select((s) => s.themeMode));
    final themeColor = ref.watch(settingsProvider.select((s) => s.themeColor));
    final customFontFileName = ref.watch(
      settingsProvider.select((s) => s.customFontFileName),
    );
    final textScaleFactor = ref.watch(
      settingsProvider.select((s) => s.textScaleFactor),
    );

    final customFontFamily =
        customFontFileName != null ? FontImportService.activeFamily : null;

    final themeMode = switch (themeModeStr) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };

    return TalkerWrapper(
      talker: talker,
      options: const TalkerWrapperOptions(enableErrorAlerts: true),
      child: MaterialApp.router(
        scaffoldMessengerKey: s1MessengerKey,
        title: S1Constants.appName,
        theme: AppTheme.lightTheme(
          themeColor,
          customFontFamily: customFontFamily,
        ),
        darkTheme: AppTheme.darkTheme(
          themeColor,
          customFontFamily: customFontFamily,
        ),
        themeMode: themeMode,
        routerConfig: _router,
        builder: (context, child) {
          final media = MediaQuery.of(context);
          return MediaQuery(
            // 档位叠在系统无障碍字号之上，而不是替换它。
            data: media.copyWith(
              textScaler: S1ComposedTextScaler.compose(
                media.textScaler,
                textScaleFactor,
              ),
            ),
            child: S1BottomOverlayStyle(
              child: S1DesktopWindowFrame(
                child: UpdatePromptHost(
                  child: WhatsNewPromptHost(
                    child: child!,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
