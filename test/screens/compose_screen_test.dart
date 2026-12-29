import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:s1er/models/post.dart';
import 'package:s1er/models/quote_info.dart';
import 'package:s1er/models/reply_submit_result.dart';
import 'package:s1er/models/new_thread_form_info.dart';
import 'package:s1er/models/edit_post_form_info.dart';
import 'package:s1er/models/edit_post_submit_result.dart';
import 'package:s1er/models/forum_attachment_upload_info.dart';
import 'package:s1er/providers/auth_provider.dart';
import 'package:s1er/providers/compose_provider.dart';
import 'package:s1er/providers/forum_name_provider.dart';
import 'package:s1er/providers/settings_provider.dart';
import 'package:s1er/screens/compose_screen.dart';
import 'package:s1er/services/app_database.dart';
import 'package:s1er/services/app_local_data.dart';
import 'package:s1er/providers/device_model_label_provider.dart';
import 'package:s1er/theme/app_theme.dart';
import 'package:s1er/utils/quote_snapshot_store.dart';
import 'package:s1er/utils/window_size.dart';
import 'package:s1er/widgets/bbcode_renderer.dart';

import '../helpers/test_local_data.dart';

void main() {
  late AppDatabase db;
  late AppLocalData local;

  setUp(() async {
    final opened = await openTestLocalData();
    db = opened.$1;
    local = opened.$2;
  });

  tearDown(() async {
    await db.close();
  });

  const replyDraftDebounce = Duration(milliseconds: 400);

  String? storedReplyDraft(String key) {
    final drafts = local.settings.get<Object>('compose_message_drafts');
    if (drafts is! Map) return null;
    return (drafts[key] as Map?)?['message'] as String?;
  }

  List<Override> buildOverrides({
    required AuthNotifier Function() auth,
    ComposeController Function(Ref ref)? compose,
  }) {
    return [
      localDataProvider.overrideWithValue(local),
      authStateProvider.overrideWith(auth),
      composeControllerProvider.overrideWith(
        compose ?? (ref) => _StubComposeController(ref),
      ),
      deviceModelLabelProvider.overrideWith((ref) async => 'TestDevice'),
    ];
  }

  final samplePost = Post(
    pid: '42',
    message: 'quoted content here',
    author: 'alice',
    authorId: '7',
    dateline: 1704067200,
    floor: 3,
  );

  testWidgets('ComposeScreen shows quote preview when draft is provided',
      (tester) async {
    final snapshotId = QuoteSnapshotStore.put(samplePost, displayFloor: 5);

    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(auth: _LoggedInAuthNotifier.new),
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: ComposeScreen(
            tid: '100',
            fid: '4',
            quoteSnapshotId: snapshotId,
            reppost: '42',
            subject: '示例主题标题',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('回复 #5 楼'), findsOneWidget);
    expect(find.textContaining('引用 #5 楼'), findsOneWidget);
    expect(find.textContaining('alice'), findsWidgets);
    // 紧凑屏默认折叠引用摘要，点开后可见全文。
    expect(find.textContaining('quoted content'), findsNothing);
    await tester.tap(find.textContaining('引用 #5 楼'));
    await tester.pumpAndSettle();
    expect(find.textContaining('quoted content'), findsOneWidget);
    expect(find.textContaining('主题 · 示例主题标题'), findsOneWidget);
    expect(find.text('发送'), findsOneWidget);
    expect(find.byTooltip('图片'), findsOneWidget);
    expect(find.byTooltip('表情'), findsOneWidget);
    expect(find.byTooltip('预览'), findsOneWidget);
    expect(find.byIcon(Icons.image_outlined), findsOneWidget);
    expect(find.byType(FilledButton), findsOneWidget);
  });

  testWidgets('compose message field disables text magnifier', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(auth: _LoggedInAuthNotifier.new),
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const ComposeScreen(
            tid: '100',
            fid: '4',
            subject: '示例主题',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(
      find.widgetWithText(TextField, '输入回复内容…'),
    );
    expect(field.magnifierConfiguration, TextMagnifierConfiguration.disabled);
  });

  testWidgets('new thread mode renders title and required category',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...buildOverrides(auth: _LoggedInAuthNotifier.new),
          forumNameProvider('4').overrideWith((ref) => '游戏论坛'),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const ComposeScreen(fid: '4', newThread: true),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('发新主题'), findsOneWidget);
    expect(find.text('游戏论坛'), findsOneWidget);
    expect(find.text('主题标题'), findsOneWidget);
    expect(find.text('主题设置 · 请选择分类'), findsOneWidget);
    expect(find.text('主题分类'), findsNothing);
    expect(find.byType(DropdownMenu<String>), findsNothing);
    expect(find.text('发送'), findsOneWidget);

    await tester.tap(find.text('主题设置 · 请选择分类'));
    await tester.pumpAndSettle();
    expect(find.text('主题设置'), findsOneWidget);
    expect(find.text('主题分类'), findsOneWidget);
    expect(find.byType(DropdownMenu<String>), findsOneWidget);
  });

  testWidgets('new thread shows inline category on wide screens',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...buildOverrides(auth: _LoggedInAuthNotifier.new),
          forumNameProvider('4').overrideWith((ref) => '游戏论坛'),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const ComposeScreen(fid: '4', newThread: true),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('主题分类'), findsOneWidget);
    expect(find.byType(DropdownMenu<String>), findsOneWidget);
    expect(find.text('主题设置 · 请选择分类'), findsNothing);
  });

  testWidgets('ComposeScreen shows simple quote banner for reppost only',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(auth: _LoggedInAuthNotifier.new),
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const ComposeScreen(
            tid: '100',
            fid: '4',
            reppost: '42',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('回复楼层'), findsOneWidget);
    expect(find.text('引用楼层'), findsOneWidget);
    expect(find.byTooltip('移除引用'), findsOneWidget);
  });

  testWidgets('ComposeScreen restores persisted message draft', (tester) async {
    local.settings.put('compose_message_drafts', {
      '100': {'message': '草稿正文内容', 'updatedAt': '2026-07-14T00:00:00.000Z'},
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(auth: _LoggedInAuthNotifier.new),
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const ComposeScreen(tid: '100', fid: '4'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, '草稿正文内容');
    expect(find.text('已恢复草稿'), findsOneWidget);
  });

  testWidgets('new thread restores persisted title, body and category',
      (tester) async {
    local.settings.put('new_thread_drafts', {
      '4': {'subject': '旧标题', 'message': '旧新帖正文', 'typeId': '1'},
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...buildOverrides(auth: _LoggedInAuthNotifier.new),
          forumNameProvider('4').overrideWith((ref) => '游戏论坛'),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const ComposeScreen(fid: '4', newThread: true),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<TextField>(find.widgetWithText(TextField, '主题标题'))
          .controller!
          .text,
      '旧标题',
    );
    expect(
      tester.widget<TextField>(find.byType(TextField).last).controller!.text,
      '旧新帖正文',
    );
    expect(find.text('主题设置 · 其他'), findsOneWidget);
    expect(find.text('已恢复草稿'), findsOneWidget);
  });

  testWidgets('new thread discard clears persisted draft', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...buildOverrides(auth: _LoggedInAuthNotifier.new),
          forumNameProvider('4').overrideWith((ref) => '游戏论坛'),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: Builder(
            builder: (context) {
              return Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              const ComposeScreen(fid: '4', newThread: true),
                        ),
                      );
                    },
                    child: const Text('open-compose'),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.tap(find.text('open-compose'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextField, '主题标题'),
      '待放弃标题',
    );
    await tester.enterText(find.byType(TextField).last, '待放弃正文');
    await tester.pumpAndSettle();
    expect(local.settings.get<Object>('new_thread_drafts'), isNotNull);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('离开发帖？'), findsOneWidget);
    await tester.tap(find.text('放弃草稿'));
    await tester.pumpAndSettle();

    expect(local.settings.get<Object>('new_thread_drafts'), isNull);
  });

  testWidgets('edit restores persisted draft with image chip', (tester) async {
    local.settings.put('edit_post_drafts', {
      '200': {
        'subject': '本地标题',
        'message': '本地正文⟦图1⟧',
        'mediaTags': ['[img]https://a.test/1.png[/img]'],
        'mediaSlots': [1],
      },
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localDataProvider.overrideWithValue(local),
          authStateProvider.overrideWith(_LoggedInAuthNotifier.new),
          composeControllerProvider.overrideWith(
            (ref) => _EditComposeController(ref),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const ComposeScreen(
            tid: '100',
            fid: '4',
            editPid: '200',
            editIsFirst: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('使用本地草稿？'), findsOneWidget);
    await tester.tap(find.text('用本地草稿'));
    await tester.pumpAndSettle();

    final texts = tester
        .widgetList<TextField>(find.byType(TextField))
        .map((field) => field.controller!.text)
        .toList();
    expect(texts, contains('本地标题'));
    expect(texts, contains('本地正文⟦图1⟧'));
    expect(find.text('图片 1'), findsOneWidget);
  });

  testWidgets('ComposeScreen preview shows QuoteBlock when quoting',
      (tester) async {
    final snapshotId = QuoteSnapshotStore.put(samplePost, displayFloor: 5);

    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(auth: _LoggedInAuthNotifier.new),
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: ComposeScreen(
            tid: '100',
            fid: '4',
            quoteSnapshotId: snapshotId,
            reppost: '42',
            subject: '示例主题标题',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '我的回复正文');
    await tester.pump();
    await tester.tap(find.byTooltip('预览'));
    await tester.pumpAndSettle();

    expect(find.text('预览'), findsWidgets);
    // 编辑页主题条 + 预览卡上方上下文，各一条。
    expect(find.text('主题 · 示例主题标题'), findsNWidgets(2));
    expect(find.text('tester'), findsWidgets);
    expect(find.text('即将回复'), findsOneWidget);
    // 回复预览不再叠「回复」角标（与副文案重复）。
    expect(find.text('回复'), findsNothing);
    expect(find.text('关闭'), findsNothing); // 默认测试视口为紧凑屏
    expect(find.text('确认发送'), findsOneWidget);
    expect(find.byType(BbcodeRenderer), findsAtLeastNWidgets(1));
    expect(find.text('我的回复正文'), findsWidgets);
  });

  testWidgets('ComposeScreen preview appends post signature', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...buildOverrides(auth: _LoggedInAuthNotifier.new),
          settingsProvider.overrideWith(
            () => SettingsNotifier(
              initial: const AppSettings(
                postSignatureEnabled: true,
                postSignatureShowDevice: true,
                postSignatureCustom: '摸鱼',
              ),
            ),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const ComposeScreen(tid: '100', fid: '4'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '预览正文');
    await tester.pump();
    await tester.tap(find.byTooltip('预览'));
    await tester.pumpAndSettle();

    expect(find.text('预览正文'), findsWidgets);
    expect(find.textContaining('摸鱼'), findsWidgets);
    expect(find.textContaining('S1er 客户端'), findsWidgets);
    expect(find.textContaining('TestDevice'), findsWidgets);
  });

  testWidgets('ComposeScreen places send and image in bottom bar',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(auth: _LoggedInAuthNotifier.new),
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const ComposeScreen(
            tid: '100',
            fid: '4',
            subject: '另一个主题',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(AppBar), findsOneWidget);
    final appBar = tester.widget<AppBar>(find.byType(AppBar));
    expect(appBar.actions, isNull);

    expect(find.textContaining('主题 · 另一个主题'), findsOneWidget);
    expect(find.text('发送'), findsOneWidget);
    expect(find.byTooltip('图片'), findsOneWidget);
    expect(find.byTooltip('表情'), findsOneWidget);
    expect(find.byTooltip('预览'), findsOneWidget);
    expect(find.byIcon(Icons.image_outlined), findsOneWidget);
  });

  testWidgets('ComposeScreen emoticon panel inserts entity into editor',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(auth: _LoggedInAuthNotifier.new),
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const ComposeScreen(tid: '100', fid: '4'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('表情'));
    await tester.pumpAndSettle();
    expect(find.text('麻将脸'), findsOneWidget);

    await tester.tap(find.byTooltip('[f:001]'));
    await tester.pump();

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, contains('[f:001]'));
  });

  testWidgets('ComposeScreen send disabled until message entered',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(auth: _LoggedInAuthNotifier.new),
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const ComposeScreen(tid: '100', fid: '4'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final sendFinder = find.widgetWithText(FilledButton, '发送');
    expect(tester.widget<FilledButton>(sendFinder).onPressed, isNull);

    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();
    expect(tester.widget<FilledButton>(sendFinder).onPressed, isNotNull);

    await tester.enterText(find.byType(TextField), '   ');
    await tester.pump();
    final clearedSend = tester.widget<FilledButton>(sendFinder);
    expect(clearedSend.onPressed, isNull);
  });

  testWidgets('ComposeScreen expands subject on tap', (tester) async {
    const longSubject = '很长的主题标题用于测试展开折叠行为一二三四五六七八九十';
    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(auth: _LoggedInAuthNotifier.new),
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const ComposeScreen(
            tid: '100',
            fid: '4',
            subject: longSubject,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.expand_more), findsOneWidget);
    await tester.tap(find.textContaining('主题 ·'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.expand_less), findsOneWidget);
  });

  testWidgets('ComposeScreen shows short image chip for long img bbcode',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(auth: _LoggedInAuthNotifier.new),
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const ComposeScreen(tid: '100', fid: '4'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    const longName = 'QQ截图20260714142502_extra_long_filename.webp';
    await tester.enterText(
      find.byType(TextField),
      '[img]https://p.sda1.dev/33/abc/$longName[/img]',
    );
    await tester.pump();

    expect(find.text('图片 1'), findsOneWidget);
    expect(find.text(longName), findsNothing);
    expect(find.byType(InputChip), findsOneWidget);
  });

  testWidgets(
      'ComposeScreen sets DPR-scaled memCacheWidth on image chip avatar',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(auth: _LoggedInAuthNotifier.new),
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const MediaQuery(
            data: MediaQueryData(devicePixelRatio: 2.5),
            child: ComposeScreen(tid: '100', fid: '4'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byType(TextField),
      '[img]https://p.sda1.dev/33/abc/sample.png[/img]',
    );
    await tester.pump();

    final cachedImage = tester.widget<CachedNetworkImage>(
      find.descendant(
        of: find.byType(InputChip),
        matching: find.byType(CachedNetworkImage),
      ),
    );
    // _ComposeImageChipAvatar._size is 24dp -> 24 * 2.5 = 60px
    expect(cachedImage.memCacheWidth, 60);
    expect(cachedImage.memCacheHeight, isNull);
  });

  testWidgets('ComposeScreen deletes chip and removes img bbcode',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(auth: _LoggedInAuthNotifier.new),
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const ComposeScreen(tid: '100', fid: '4'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byType(TextField),
      'x[img]https://example.com/a.png[/img]y',
    );
    await tester.pump();
    expect(find.text('图片 1'), findsOneWidget);

    await tester.tap(
      find.descendant(
        of: find.byType(InputChip),
        matching: find.byIcon(Icons.close),
      ),
    );
    await tester.pump();

    expect(find.text('图片 1'), findsNothing);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text.contains('[img]'), isFalse);
  });

  testWidgets('ComposeScreen redirects to login when not authenticated',
      (tester) async {
    final router = GoRouter(
      initialLocation: '/compose',
      routes: [
        GoRoute(
          path: '/compose',
          builder: (context, state) => const ComposeScreen(
            tid: '100',
            fid: '4',
          ),
        ),
        GoRoute(
          path: '/login',
          builder: (context, state) => const Scaffold(
            body: Center(child: Text('Login Page')),
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(auth: _LoggedOutAuthNotifier.new),
        child: MaterialApp.router(
          theme: AppTheme.lightTheme('purple'),
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Login Page'), findsOneWidget);
  });

  testWidgets('ComposeScreen without tid shows error state', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(auth: _LoggedInAuthNotifier.new),
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const ComposeScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('无法回复'), findsOneWidget);
    expect(find.textContaining('暂不支持从此处回复'), findsOneWidget);
  });

  testWidgets('ComposeScreen constrains form width on wide screens',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(auth: _LoggedInAuthNotifier.new),
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const ComposeScreen(tid: '100', fid: '4'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('compose_desktop_card')), findsOneWidget);
    // standard 限宽 1040，Card 左右各 24 padding。
    expect(
      tester.getSize(find.byType(TextField).first).width,
      S1Breakpoints.contentWidthLarge - 48,
    );
  });

  testWidgets('reply success clears draft and pops compose', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(
          auth: _LoggedInAuthNotifier.new,
          compose: (ref) => _ReplyResultComposeController(
            ref,
            result: const ReplySubmitResult(pid: '9', tid: '100'),
          ),
        ),
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const ComposeScreen(
                        tid: '100',
                        fid: '4',
                      ),
                    ),
                  ),
                  child: const Text('Thread Page'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Thread Page'));
    await tester.pumpAndSettle();

    const draftText = '成功回复正文';
    await tester.enterText(find.byType(TextField), draftText);
    await tester.pump(replyDraftDebounce);
    await tester.tap(find.text('发送'));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text('回复成功'), findsOneWidget);
    expect(find.text('Thread Page'), findsOneWidget);
    expect(storedReplyDraft('100'), isNull);
  });

  testWidgets('reply rejected keeps draft on compose screen', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(
          auth: _LoggedInAuthNotifier.new,
          compose: (ref) => _ReplyResultComposeController(
            ref,
            result: const ReplySubmitResult.rejected('内容过长'),
          ),
        ),
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const ComposeScreen(tid: '100', fid: '4'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    const draftText = '失败回复正文';
    await tester.enterText(find.byType(TextField), draftText);
    await tester.pump(replyDraftDebounce);
    await tester.tap(find.text('发送'));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text('内容过长'), findsOneWidget);
    expect(find.text(draftText), findsOneWidget);
    expect(find.byType(ComposeScreen), findsOneWidget);
    expect(storedReplyDraft('100'), draftText);
  });

  testWidgets('reply uncertain keeps draft and shows banner', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: buildOverrides(
          auth: _LoggedInAuthNotifier.new,
          compose: (ref) => _ReplyResultComposeController(
            ref,
            result: const ReplySubmitResult.uncertain('回复状态不明确'),
          ),
        ),
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const ComposeScreen(tid: '100', fid: '4'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    const draftText = '不确定回复正文';
    await tester.enterText(find.byType(TextField), draftText);
    await tester.pump(replyDraftDebounce);
    await tester.tap(find.text('发送'));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.textContaining('回复状态不明确'), findsWidgets);
    expect(find.text(draftText), findsOneWidget);
    expect(find.byType(ComposeScreen), findsOneWidget);
    expect(storedReplyDraft('100'), draftText);
  });

  testWidgets('ComposeScreen edit bottom bar fits narrow width',
      (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    Object? layoutError;
    final previousOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      final message = details.exceptionAsString();
      if (message.contains('RenderFlex overflowed')) {
        layoutError = details.exception;
      } else {
        previousOnError?.call(details);
      }
    };
    addTearDown(() {
      FlutterError.onError = previousOnError;
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localDataProvider.overrideWithValue(local),
          authStateProvider.overrideWith(_LoggedInAuthNotifier.new),
          composeControllerProvider.overrideWith(
            (ref) => _EditComposeController(ref),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: const ComposeScreen(
            tid: '100',
            fid: '4',
            editPid: '200',
            editIsFirst: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(layoutError, isNull);
    expect(find.text('保存'), findsOneWidget);
    expect(find.byTooltip('表情'), findsOneWidget);
    expect(find.byTooltip('图片'), findsOneWidget);
  });
}

class _ReplyResultComposeController extends _StubComposeController {
  _ReplyResultComposeController(super.ref, {required this.result});

  final ReplySubmitResult result;

  @override
  Future<ReplySubmitResult> submitReply({
    required String tid,
    required String fid,
    required String message,
    QuoteInfo? quoteInfo,
    Post? quotedPost,
  }) async {
    return result;
  }
}

class _EditComposeController extends ComposeController {
  _EditComposeController(super.ref);

  @override
  Future<ForumAttachmentUploadInfo?> prefetchAttachmentUploadInfo({
    required String fid,
    String? tid,
    String? editPid,
    ForumAttachmentUploadInfo? seed,
  }) async =>
      null;

  @override
  Future<EditPostFormInfo> fetchEditPostForm({
    required String fid,
    required String tid,
    required String pid,
    required bool isFirst,
  }) async {
    return const EditPostFormInfo(
      subject: '原标题',
      message: '原始正文',
      formhash: 'fixture',
      isFirst: true,
    );
  }

  @override
  Future<EditPostSubmitResult> submitEditPost({
    required String fid,
    required String tid,
    required String pid,
    required bool isFirst,
    required String subject,
    required String message,
    String? typeId,
    String? readPerm,
    required EditPostFormInfo baseline,
  }) async {
    return const EditPostSubmitResult.success(message: '编辑成功');
  }
}

class _StubComposeController extends ComposeController {
  _StubComposeController(super.ref);

  @override
  Future<QuoteInfo?> prefetchQuote({
    required String tid,
    required String pid,
  }) async {
    return const QuoteInfo(
      noticeAuthor: 'encoded',
      noticeTrimStr:
          '[quote][url=forum.php?mod=redirect&goto=findpost&pid=42&ptid=100]'
          'alice 发表于 2024[/url]\nquoted body[/quote]',
    );
  }

  @override
  Future<ForumAttachmentUploadInfo?> prefetchAttachmentUploadInfo({
    required String fid,
    String? tid,
    String? editPid,
    ForumAttachmentUploadInfo? seed,
  }) async {
    return null;
  }

  @override
  Future<ReplySubmitResult> submitReply({
    required String tid,
    required String fid,
    required String message,
    QuoteInfo? quoteInfo,
    Post? quotedPost,
  }) async {
    return ReplySubmitResult(pid: '1', tid: tid);
  }

  @override
  Future<NewThreadFormInfo> fetchNewThreadForm({required String fid}) async {
    return const NewThreadFormInfo(
      threadTypes: {'1': '其他'},
      typeRequired: true,
      formhash: 'fixture',
    );
  }
}

class _LoggedInAuthNotifier extends AuthNotifier {
  @override
  AuthState build() => AuthState(isLoggedIn: true, username: 'tester');
}

class _LoggedOutAuthNotifier extends AuthNotifier {
  @override
  AuthState build() => AuthState();
}
