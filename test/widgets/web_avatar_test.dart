import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/models/image_load_policy.dart';
import 'package:s1er/providers/connectivity_provider.dart';
import 'package:s1er/providers/settings_provider.dart';
import 'package:s1er/services/s1_image_cache.dart';
import 'package:s1er/theme/app_theme.dart';
import 'package:s1er/widgets/avatar_fallback.dart';
import 'package:s1er/widgets/force_show_images.dart';
import 'package:s1er/widgets/s1_click_region.dart';
import 'package:s1er/widgets/web_avatar.dart';
import 'package:s1er/widgets/web_avatar_html.dart';

class _FakeFileInfo implements FileInfo {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _ProbeCacheManager implements CacheManager {
  _ProbeCacheManager({this.onGetFileFromCache});

  final Future<FileInfo?> Function(String url)? onGetFileFromCache;
  final List<String> probedUrls = [];

  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) {
    probedUrls.add(key);
    final handler = onGetFileFromCache;
    if (handler != null) return handler(key);
    return Future<FileInfo?>.value(null);
  }

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) {
    return const Stream<FileResponse>.empty();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _MutableSettingsNotifier extends SettingsNotifier {
  _MutableSettingsNotifier(AppSettings initial) : super(initial: initial);

  @override
  void setAvatarLoadPolicy(ImageLoadPolicy policy) {
    state = state.copyWith(avatarLoadPolicy: policy);
  }
}

void main() {
  late _ProbeCacheManager cacheManager;

  setUp(() {
    cacheManager = _ProbeCacheManager();
    S1ImageCache.debugSetManager(cacheManager);
  });

  tearDown(() {
    S1ImageCache.debugSetManager(null);
  });

  testWidgets('WebAvatar shows letter fallback when avatar policy is manual',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(
            () => SettingsNotifier(
              initial:
                  const AppSettings(avatarLoadPolicy: ImageLoadPolicy.manual),
            ),
          ),
          wifiConnectedProvider.overrideWith((ref) => Stream.value(true)),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const Scaffold(
            body: WebAvatar(
              url: 'https://avatar.stage1st.com/avatar.php?uid=1&size=small',
              fallbackLetter: 'A',
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(AvatarFallbackLetter), findsOneWidget);
    expect(find.text('A'), findsOneWidget);

    final region = tester.widget<MouseRegion>(
      find.descendant(
        of: find.byType(WebAvatar),
        matching: find.byType(MouseRegion),
      ),
    );
    expect(region.cursor, SystemMouseCursors.click);
  });

  testWidgets('WebAvatar tap requests load under manual policy',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(
            () => SettingsNotifier(
              initial:
                  const AppSettings(avatarLoadPolicy: ImageLoadPolicy.manual),
            ),
          ),
          wifiConnectedProvider.overrideWith((ref) => Stream.value(true)),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const Scaffold(
            body: WebAvatar(
              url: 'https://avatar.stage1st.com/avatar.php?uid=1&size=small',
              fallbackLetter: 'A',
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byType(S1ClickRegion));
    await tester.pump();

    expect(find.byType(AvatarFallbackLetter), findsNothing);
  });

  testWidgets(
      'WebAvatar skips disk cache probe under always policy on init and update',
      (tester) async {
    Widget buildAvatar(String url) {
      return ProviderScope(
        overrides: [
          settingsProvider.overrideWith(
            () => SettingsNotifier(
              initial:
                  const AppSettings(avatarLoadPolicy: ImageLoadPolicy.always),
            ),
          ),
          wifiConnectedProvider.overrideWith((ref) => Stream.value(true)),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: Scaffold(
            body: WebAvatar(url: url, fallbackLetter: 'A'),
          ),
        ),
      );
    }

    await tester.pumpWidget(
      buildAvatar('https://avatar.stage1st.com/avatar.php?uid=1&size=small'),
    );
    await tester.pump();

    expect(cacheManager.probedUrls, isEmpty);
    expect(find.byType(CachedNetworkImage), findsOneWidget);

    await tester.pumpWidget(
      buildAvatar('https://avatar.stage1st.com/avatar.php?uid=2&size=small'),
    );
    await tester.pump();

    expect(cacheManager.probedUrls, isEmpty);
    expect(find.byType(CachedNetworkImage), findsOneWidget);
  });

  testWidgets(
      'WebAvatar skips disk cache probe when ForceShowImages is enabled',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(
            () => SettingsNotifier(
              initial:
                  const AppSettings(avatarLoadPolicy: ImageLoadPolicy.manual),
            ),
          ),
          wifiConnectedProvider.overrideWith((ref) => Stream.value(true)),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const Scaffold(
            body: ForceShowImages(
              enabled: true,
              child: WebAvatar(
                url: 'https://avatar.stage1st.com/avatar.php?uid=3&size=small',
                fallbackLetter: 'F',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(cacheManager.probedUrls, isEmpty);
    expect(find.byType(CachedNetworkImage), findsOneWidget);
  });

  testWidgets('WebAvatar skips disk cache probe when url is null or empty',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(
            () => SettingsNotifier(
              initial:
                  const AppSettings(avatarLoadPolicy: ImageLoadPolicy.manual),
            ),
          ),
          wifiConnectedProvider.overrideWith((ref) => Stream.value(true)),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const Scaffold(
            body: Column(
              children: [
                WebAvatar(url: null, fallbackLetter: 'N'),
                WebAvatar(url: '', fallbackLetter: 'E'),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(cacheManager.probedUrls, isEmpty);
    expect(find.byType(AvatarFallbackLetter), findsNWidgets(2));
  });

  testWidgets('WebAvatar ignores stale disk cache probe after url changes',
      (tester) async {
    const urlA = 'https://avatar.stage1st.com/avatar.php?uid=10&size=small';
    const urlB = 'https://avatar.stage1st.com/avatar.php?uid=20&size=small';
    final completerA = Completer<FileInfo?>();

    cacheManager = _ProbeCacheManager(
      onGetFileFromCache: (url) {
        if (url == urlA) return completerA.future;
        return Future<FileInfo?>.value(null);
      },
    );
    S1ImageCache.debugSetManager(cacheManager);

    final urlNotifier = ValueNotifier<String>(urlA);
    addTearDown(urlNotifier.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(
            () => SettingsNotifier(
              initial:
                  const AppSettings(avatarLoadPolicy: ImageLoadPolicy.manual),
            ),
          ),
          wifiConnectedProvider.overrideWith((ref) => Stream.value(true)),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: Scaffold(
            body: ValueListenableBuilder<String>(
              valueListenable: urlNotifier,
              builder: (_, url, __) => WebAvatar(url: url, fallbackLetter: 'S'),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(cacheManager.probedUrls, [urlA]);

    urlNotifier.value = urlB;
    await tester.pump();
    await tester.pump();

    expect(cacheManager.probedUrls, [urlA, urlB]);
    expect(find.byType(AvatarFallbackLetter), findsOneWidget);

    // Late completion for the old URL must not overwrite state for urlB.
    completerA.complete(_FakeFileInfo());
    await tester.pump();

    expect(find.byType(AvatarFallbackLetter), findsOneWidget);
    expect(find.byType(CachedNetworkImage), findsNothing);
  });

  testWidgets(
      'WebAvatar probes disk cache when policy transitions from always to manual',
      (tester) async {
    const url = 'https://avatar.stage1st.com/avatar.php?uid=30&size=small';
    final settingsNotifier = _MutableSettingsNotifier(
      const AppSettings(avatarLoadPolicy: ImageLoadPolicy.always),
    );

    cacheManager = _ProbeCacheManager(
      onGetFileFromCache: (_) async => _FakeFileInfo(),
    );
    S1ImageCache.debugSetManager(cacheManager);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(() => settingsNotifier),
          wifiConnectedProvider.overrideWith((ref) => Stream.value(true)),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const Scaffold(
            body: WebAvatar(url: url, fallbackLetter: 'P'),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(cacheManager.probedUrls, isEmpty);
    expect(find.byType(CachedNetworkImage), findsOneWidget);

    settingsNotifier.setAvatarLoadPolicy(ImageLoadPolicy.manual);
    await tester.pump();
    await tester.pump();

    expect(cacheManager.probedUrls, [url]);
    expect(find.byType(CachedNetworkImage), findsOneWidget);
  });

  testWidgets(
      'WebAvatar probes disk cache when wifi disconnects under wifiOnly policy',
      (tester) async {
    const url = 'https://avatar.stage1st.com/avatar.php?uid=31&size=small';
    final wifiController = StreamController<bool>();
    addTearDown(wifiController.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(
            () => SettingsNotifier(
              initial:
                  const AppSettings(avatarLoadPolicy: ImageLoadPolicy.wifiOnly),
            ),
          ),
          wifiConnectedProvider.overrideWith((ref) => wifiController.stream),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const Scaffold(
            body: WebAvatar(url: url, fallbackLetter: 'W'),
          ),
        ),
      ),
    );
    wifiController.add(true);
    await tester.pump();

    expect(cacheManager.probedUrls, isEmpty);
    expect(find.byType(CachedNetworkImage), findsOneWidget);

    wifiController.add(false);
    await tester.pump();
    await tester.pump();

    expect(cacheManager.probedUrls, [url]);
    expect(find.byType(AvatarFallbackLetter), findsOneWidget);
  });

  testWidgets(
      'WebAvatar sets DPR-scaled memCacheWidth and clamps tiny sizes to 1',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(
            () => SettingsNotifier(
              initial:
                  const AppSettings(avatarLoadPolicy: ImageLoadPolicy.always),
            ),
          ),
          wifiConnectedProvider.overrideWith((ref) => Stream.value(true)),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const MediaQuery(
            data: MediaQueryData(devicePixelRatio: 2.5),
            child: Scaffold(
              body: Column(
                children: [
                  WebAvatar(
                    url: 'https://avatar.stage1st.com/avatar.php?uid=40',
                    radius: 20,
                    fallbackLetter: 'A',
                  ),
                  WebAvatar(
                    url: 'https://avatar.stage1st.com/avatar.php?uid=41',
                    radius: 0,
                    fallbackLetter: 'Z',
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final images = tester
        .widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage))
        .toList();
    expect(images, hasLength(2));
    // radius 20 -> size 40 * 2.5 = 100
    expect(images[0].memCacheWidth, 100);
    expect(images[0].memCacheHeight, isNull);
    // radius 0 -> clamped to 1
    expect(images[1].memCacheWidth, 1);
    expect(images[1].memCacheHeight, isNull);
  });

  testWidgets(
      'buildHtmlAvatar sets DPR-scaled cacheWidth and leaves height null',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme('purple'),
        home: MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 3.0),
          child: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  buildHtmlAvatar(
                    context,
                    'https://avatar.stage1st.com/avatar.php?uid=50',
                    20,
                    'H',
                  ),
                  buildHtmlAvatar(
                    context,
                    'https://avatar.stage1st.com/avatar.php?uid=51',
                    0,
                    'Z',
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final images = tester.widgetList<Image>(find.byType(Image)).toList();
    expect(images, hasLength(2));

    expect(images[0].image, isA<ResizeImage>());
    final resized0 = images[0].image as ResizeImage;
    // radius 20 -> size 40 * 3.0 = 120
    expect(resized0.width, 120);
    expect(resized0.height, isNull);

    expect(images[1].image, isA<ResizeImage>());
    final resized1 = images[1].image as ResizeImage;
    // radius 0 -> clamped to 1
    expect(resized1.width, 1);
    expect(resized1.height, isNull);
  });

  testWidgets('null or empty url renders fallback without ProviderScope',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme('purple'),
        home: const Scaffold(
          body: Column(
            children: [
              WebAvatar(url: null, fallbackLetter: 'N'),
              WebAvatar(url: '', fallbackLetter: 'E'),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('N'), findsOneWidget);
    expect(find.text('E'), findsOneWidget);
    expect(find.byType(CachedNetworkImage), findsNothing);
  });
}
