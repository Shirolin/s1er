import 'dart:async';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/config/api_config.dart';
import 'package:s1er/config/constants.dart';
import 'package:s1er/theme/app_theme.dart';
import 'package:s1er/widgets/esa_verification_dialog.dart';
import 'package:url_launcher/url_launcher.dart';

bool _testIsEsaCookieName(String name) {
  final lower = name.toLowerCase();
  return lower == 'acw_tc' ||
      lower == 'cdn_sec_tc' ||
      lower == 'acw_sc__v3' ||
      lower.startsWith('acw_sc__');
}

void main() {
  final targetUri = Uri.parse('${ApiConfig.baseUrl}/forum.php?mobile=2');

  group('isAllowedEsaVerificationUri', () {
    test('放行 Stage1st 与阿里云 ESA 验证相关域名', () {
      final allowed = [
        'https://stage1st.com/2b/forum.php?mobile=2',
        'https://bbs.stage1st.com/2b/forum.php',
        'https://www.saraba1st.com/2b/',
        'https://g.alicdn.com/AWSC/AWSC/awsc.js',
        'https://o.alicdn.com/captcha-frontend/aliyunCaptcha/AliyunCaptcha.js',
        'https://captcha.aliyun.com/verify',
        'https://cf.aliyuncs.com/check',
        'https://gm.mmstat.com/log',
        'https://assets.tbcdn.cn/foo.js',
        'https://static.geetest.com/v4/gt4.js',
      ];
      for (final url in allowed) {
        expect(
          isAllowedEsaVerificationUri(Uri.parse(url)),
          isTrue,
          reason: 'expected allowed: $url',
        );
      }
    });

    test('拒绝无关外站、伪造后缀及非 HTTP 协议', () {
      final blocked = [
        'https://example.com/',
        'https://evil-stage1st.com/2b/',
        'https://stage1st.com.evil.org/',
        'https://notalicdn.com/script.js',
        'javascript:alert(1)',
        'file:///etc/passwd',
        'intent://scan/#Intent;end',
      ];
      for (final url in blocked) {
        expect(
          isAllowedEsaVerificationUri(Uri.parse(url)),
          isFalse,
          reason: 'expected blocked: $url',
        );
      }
    });
  });

  group('hasEsaPassCookie', () {
    test('已离开验证页且存在新的非空 acw_sc__v3 时判定通过', () {
      final cookies = [
        Cookie('acw_tc', 'tc-token'),
        Cookie('acw_sc__v3', 'new-clearance-token'),
      ];
      expect(
        hasEsaPassCookie(
          cookies,
          isEsaCookieName: _testIsEsaCookieName,
          pageTitle: 'Stage1st - 动漫游戏论坛',
          previousClearanceValue: 'old-wifi-token',
          isStillChallengePage: false,
        ),
        isTrue,
      );
    });

    test('仍停留在验证页（标题为 Verification 或 isStillChallengePage=true）时绝不误判通过', () {
      final cookies = [
        Cookie('acw_tc', 'tc-token'),
        Cookie('acw_sc__v3', 'clearance-token'),
      ];
      expect(
        hasEsaPassCookie(
          cookies,
          isEsaCookieName: _testIsEsaCookieName,
          pageTitle: 'Verification',
        ),
        isFalse,
      );
      expect(
        hasEsaPassCookie(
          cookies,
          isEsaCookieName: _testIsEsaCookieName,
          pageTitle: 'Stage1st',
          isStillChallengePage: true,
        ),
        isFalse,
      );
    });

    test('acw_sc__v3 与打开前旧票据相同时判定未通过（防止切网旧 Cookie 秒退）', () {
      final cookies = [
        Cookie('acw_tc', 'tc-token'),
        Cookie('acw_sc__v3', 'old-wifi-token'),
      ];
      expect(
        hasEsaPassCookie(
          cookies,
          isEsaCookieName: _testIsEsaCookieName,
          pageTitle: 'Stage1st',
          previousClearanceValue: 'old-wifi-token',
        ),
        isFalse,
      );
    });

    test('仅有 acw_tc 且标题仍为 Verification 时判定未通过', () {
      final cookies = [Cookie('acw_tc', 'tc-token')];
      expect(
        hasEsaPassCookie(
          cookies,
          isEsaCookieName: _testIsEsaCookieName,
          pageTitle: 'Verification',
        ),
        isFalse,
      );
      expect(
        hasEsaPassCookie(
          cookies,
          isEsaCookieName: _testIsEsaCookieName,
          pageTitle: 'Just a moment...',
        ),
        isFalse,
      );
      expect(
        hasEsaPassCookie(
          cookies,
          isEsaCookieName: _testIsEsaCookieName,
          pageTitle: null,
        ),
        isFalse,
      );
    });

    test(
        '仅有 acw_tc / cdn_sec_tc 时即使标题非 Verification 也判定未通过（防止 Android URL 标题误触发循环）',
        () {
      final cookies = [
        Cookie('acw_tc', 'tc-token'),
        Cookie('cdn_sec_tc', 'sec-token'),
      ];
      expect(
        hasEsaPassCookie(
          cookies,
          isEsaCookieName: _testIsEsaCookieName,
          pageTitle: 'stage1st.com/2b/forum.php?mobile=2',
        ),
        isFalse,
      );
      expect(
        hasEsaPassCookie(
          cookies,
          isEsaCookieName: _testIsEsaCookieName,
          pageTitle: 'Stage1st - 动漫游戏论坛',
        ),
        isFalse,
      );
    });

    test('空列表或空值 Cookie 判定未通过', () {
      expect(
        hasEsaPassCookie(
          const [],
          isEsaCookieName: _testIsEsaCookieName,
          pageTitle: 'Stage1st',
        ),
        isFalse,
      );
      expect(
        hasEsaPassCookie(
          [Cookie('acw_sc__v3', '')],
          isEsaCookieName: _testIsEsaCookieName,
          pageTitle: 'Stage1st',
        ),
        isFalse,
      );
    });
  });

  group('showEsaVerificationDialog', () {
    Widget buildHost({
      required VoidCallback onOpen,
      required void Function(BuildContext context) trigger,
    }) {
      return MaterialApp(
        theme: AppTheme.lightTheme('purple'),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () {
                  onOpen();
                  trigger(context);
                },
                child: const Text('打开验证'),
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('展示标题、副标题、刷新/关闭与底部手动检查按钮，自动通过时关闭并返回 Cookie', (tester) async {
      List<Cookie>? result;
      void Function(List<Cookie>)? triggerVerified;
      var reloadCount = 0;
      var actionsRegistered = false;

      await tester.pumpWidget(
        buildHost(
          onOpen: () {},
          trigger: (context) {
            showEsaVerificationDialog(
              context,
              targetUri: targetUri,
              userAgent: S1Constants.mobileUserAgent,
              isEsaCookieName: _testIsEsaCookieName,
              webViewBuilder: (
                context, {
                required targetUri,
                required userAgent,
                required isEsaCookieName,
                required onProgressChanged,
                required onLoadStateChanged,
                required onVerified,
                required onActionsReady,
                required onOpenInBrowser,
              }) {
                triggerVerified = onVerified;
                if (!actionsRegistered) {
                  actionsRegistered = true;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    onActionsReady(
                      EsaWebViewActions(
                        reload: () async => reloadCount++,
                        checkCookies: () async => null,
                      ),
                    );
                  });
                }
                return const Center(child: Text('mock-webview'));
              },
            ).then((value) => result = value);
          },
        ),
      );

      await tester.tap(find.text('打开验证'));
      await tester.pumpAndSettle();

      expect(find.text('安全验证'), findsOneWidget);
      expect(find.text('完成滑块后将自动返回'), findsOneWidget);
      expect(find.text('mock-webview'), findsOneWidget);
      expect(find.text('滑块通过后未自动返回？'), findsOneWidget);
      expect(find.text('我已完成验证'), findsOneWidget);

      await tester.tap(find.byTooltip('刷新'));
      await tester.pump();
      expect(reloadCount, 1);

      triggerVerified?.call([Cookie('acw_sc__v3', 'ok-token')]);
      // 通过后先展示原生过渡遮罩，避免闪现论坛网页
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('安全验证已通过'), findsOneWidget);
      expect(find.text('正在返回论坛…'), findsOneWidget);

      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.single.name, 'acw_sc__v3');
      expect(result!.single.value, 'ok-token');
      expect(find.text('安全验证'), findsNothing);
    });

    testWidgets('手动点击「我已完成验证」：未通过时轻提示，通过后返回 Cookie', (tester) async {
      List<Cookie>? result;
      List<Cookie>? nextCheckResult;
      var actionsRegistered = false;

      await tester.pumpWidget(
        buildHost(
          onOpen: () {},
          trigger: (context) {
            showEsaVerificationDialog(
              context,
              targetUri: targetUri,
              userAgent: S1Constants.mobileUserAgent,
              isEsaCookieName: _testIsEsaCookieName,
              webViewBuilder: (
                context, {
                required targetUri,
                required userAgent,
                required isEsaCookieName,
                required onProgressChanged,
                required onLoadStateChanged,
                required onVerified,
                required onActionsReady,
                required onOpenInBrowser,
              }) {
                if (!actionsRegistered) {
                  actionsRegistered = true;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    onActionsReady(
                      EsaWebViewActions(
                        reload: () async {},
                        checkCookies: () async => nextCheckResult,
                      ),
                    );
                  });
                }
                return const SizedBox.expand();
              },
            ).then((value) => result = value);
          },
        ),
      );

      await tester.tap(find.text('打开验证'));
      await tester.pumpAndSettle();

      // 首次检查未通过
      await tester.tap(find.text('我已完成验证'));
      await tester.pumpAndSettle();
      expect(find.text('尚未检测到验证通过，请先完成滑块'), findsOneWidget);
      expect(result, isNull);

      // 第二次检查通过
      nextCheckResult = [
        Cookie('acw_tc', 'tc'),
        Cookie('acw_sc__v3', 'passed'),
      ];
      await tester.tap(find.text('我已完成验证'));
      await tester.pumpAndSettle();
      expect(result?.length, 2);
      expect(find.text('安全验证'), findsNothing);
    });

    testWidgets('点击顶栏关闭按钮返回 null', (tester) async {
      var finished = false;
      List<Cookie>? result = [Cookie('sentinel', '1')];

      await tester.pumpWidget(
        buildHost(
          onOpen: () {},
          trigger: (context) {
            showEsaVerificationDialog(
              context,
              targetUri: targetUri,
              userAgent: S1Constants.mobileUserAgent,
              isEsaCookieName: _testIsEsaCookieName,
              webViewBuilder: (
                context, {
                required targetUri,
                required userAgent,
                required isEsaCookieName,
                required onProgressChanged,
                required onLoadStateChanged,
                required onVerified,
                required onActionsReady,
                required onOpenInBrowser,
              }) =>
                  const SizedBox.expand(),
            ).then((value) {
              finished = true;
              result = value;
            });
          },
        ),
      );

      await tester.tap(find.text('打开验证'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();

      expect(finished, isTrue);
      expect(result, isNull);
    });

    testWidgets('点击顶栏关闭按钮时若已签发通行 Cookie 则顺手带回主应用', (tester) async {
      var finished = false;
      var actionsSent = false;
      List<Cookie>? result;

      await tester.pumpWidget(
        buildHost(
          onOpen: () {},
          trigger: (context) {
            showEsaVerificationDialog(
              context,
              targetUri: targetUri,
              userAgent: S1Constants.mobileUserAgent,
              isEsaCookieName: _testIsEsaCookieName,
              webViewBuilder: (
                context, {
                required targetUri,
                required userAgent,
                required isEsaCookieName,
                required onProgressChanged,
                required onLoadStateChanged,
                required onVerified,
                required onActionsReady,
                required onOpenInBrowser,
              }) {
                if (!actionsSent) {
                  actionsSent = true;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    onActionsReady(
                      EsaWebViewActions(
                        reload: () async {},
                        checkCookies: () async => [
                          Cookie('acw_sc__v3', 'rescued-token'),
                        ],
                      ),
                    );
                  });
                }
                return const SizedBox.expand();
              },
            ).then((value) {
              finished = true;
              result = value;
            });
          },
        ),
      );

      await tester.tap(find.text('打开验证'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();

      expect(finished, isTrue);
      expect(result?.map((c) => c.value), ['rescued-token']);
    });

    testWidgets(
      'Linux 降级平台展示外部浏览器提示并调用 browserLauncher',
      (tester) async {
        Uri? launchedUri;
        LaunchMode? launchedMode;

        await tester.pumpWidget(
          buildHost(
            onOpen: () {},
            trigger: (context) {
              showEsaVerificationDialog(
                context,
                targetUri: targetUri,
                userAgent: S1Constants.mobileUserAgent,
                isEsaCookieName: _testIsEsaCookieName,
                browserLauncher: (
                  uri, {
                  mode = LaunchMode.platformDefault,
                }) async {
                  launchedUri = uri;
                  launchedMode = mode;
                  return true;
                },
              );
            },
          ),
        );

        await tester.tap(find.text('打开验证'));
        await tester.pumpAndSettle();

        expect(find.text('当前平台不支持内置安全验证'), findsOneWidget);
        expect(find.text('在浏览器打开论坛'), findsOneWidget);
        expect(find.text('我已完成验证'), findsNothing);

        await tester.tap(find.text('在浏览器打开论坛'));
        await tester.pumpAndSettle();

        expect(launchedUri, targetUri);
        expect(launchedMode, LaunchMode.externalApplication);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets('加载中、确认结果与加载失败态均覆盖原生提示层并支持重新加载恢复', (tester) async {
      void Function(EsaWebViewLoadState)? emitLoadState;
      var reloadCount = 0;
      var actionsSent = false;

      await tester.pumpWidget(
        buildHost(
          onOpen: () {},
          trigger: (context) {
            showEsaVerificationDialog(
              context,
              targetUri: targetUri,
              isEsaCookieName: _testIsEsaCookieName,
              webViewBuilder: (
                context, {
                required targetUri,
                required userAgent,
                required isEsaCookieName,
                required onProgressChanged,
                required onLoadStateChanged,
                required onVerified,
                required onActionsReady,
                required onOpenInBrowser,
              }) {
                emitLoadState = onLoadStateChanged;
                if (!actionsSent) {
                  actionsSent = true;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    onActionsReady(
                      EsaWebViewActions(
                        reload: () async => reloadCount++,
                        checkCookies: () async => null,
                      ),
                    );
                  });
                }
                return const Center(child: Text('mock-slider'));
              },
            );
          },
        ),
      );

      await tester.tap(find.text('打开验证'));
      await tester.pumpAndSettle();

      // 1. 加载态遮罩
      emitLoadState!(const EsaWebViewLoadState.loading());
      await tester.pump();
      expect(find.text('正在加载安全验证…'), findsOneWidget);

      // 2. 二次跳转确认态遮罩（遮住论坛网页）
      emitLoadState!(const EsaWebViewLoadState.verifying());
      await tester.pump();
      expect(find.text('正在确认验证结果…'), findsOneWidget);

      // 3. 错误态遮罩 + 点击重新加载恢复
      emitLoadState!(const EsaWebViewLoadState.error('连接超时，请检查网络'));
      await tester.pump();
      expect(find.text('验证页面加载失败'), findsOneWidget);
      expect(find.text('连接超时，请检查网络'), findsOneWidget);

      await tester.tap(find.text('重新加载'));
      await tester.pump();
      expect(reloadCount, 1);
      expect(find.text('正在加载安全验证…'), findsOneWidget);

      // 4. 恢复就绪并关闭，确保慢加载计时器已清理
      emitLoadState!(const EsaWebViewLoadState.ready());
      await tester.pump();
      expect(find.text('正在加载安全验证…'), findsNothing);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
    });

    testWidgets('Windows 原生伴随弹窗支持切到验证窗口、自动关闭返回 Cookie 及不可用降级浏览器',
        (tester) async {
      final runnerCompleter = Completer<EsaNativeWindowResult>();
      var bringToFrontCount = 0;
      List<Cookie>? result;

      await tester.pumpWidget(
        buildHost(
          onOpen: () {},
          trigger: (context) {
            showEsaVerificationDialog(
              context,
              targetUri: targetUri,
              isEsaCookieName: _testIsEsaCookieName,
              nativeWindowRunner: (uri, {required darkMode}) =>
                  runnerCompleter.future,
              onBringNativeWindowToFront: () async => bringToFrontCount++,
              onCancelNativeWindow: () async {},
            ).then((value) => result = value);
          },
        ),
      );

      await tester.tap(find.text('打开验证'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('正在进行安全验证'), findsOneWidget);
      await tester.tap(find.text('切到验证窗口'));
      await tester.pump();
      expect(bringToFrontCount, 1);

      runnerCompleter.complete(
        EsaNativeWindowResult(cookies: [Cookie('acw_sc__v3', 'win-pass')]),
      );
      await tester.pumpAndSettle();

      expect(result?.single.value, 'win-pass');
      expect(find.text('正在进行安全验证'), findsNothing);

      // WebView2 不可用时切换为友好提示并允许外部浏览器打开
      Uri? launchedUri;
      await tester.pumpWidget(
        buildHost(
          onOpen: () {},
          trigger: (context) {
            showEsaVerificationDialog(
              context,
              targetUri: targetUri,
              isEsaCookieName: _testIsEsaCookieName,
              nativeWindowRunner: (uri, {required darkMode}) async =>
                  const EsaNativeWindowResult(
                unavailableReason: 'WebView2 missing',
              ),
              browserLauncher: (
                uri, {
                mode = LaunchMode.platformDefault,
              }) async {
                launchedUri = uri;
                return true;
              },
            );
          },
        ),
      );

      await tester.tap(find.text('打开验证'));
      await tester.pumpAndSettle();

      expect(find.text('无法打开内置验证窗口'), findsOneWidget);
      await tester.tap(find.text('在浏览器打开论坛'));
      await tester.pumpAndSettle();
      expect(launchedUri, targetUri);
    });
  });
}
