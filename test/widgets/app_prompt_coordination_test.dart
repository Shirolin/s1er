import 'dart:async';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:s1er/config/api_config.dart';
import 'package:s1er/models/app_update_manifest.dart';
import 'package:s1er/models/whats_new_entry.dart';
import 'package:s1er/providers/app_prompt_coordinator.dart';
import 'package:s1er/providers/esa_verification_provider.dart';
import 'package:s1er/providers/settings_provider.dart';
import 'package:s1er/providers/talker_provider.dart';
import 'package:s1er/providers/update_check_provider.dart';
import 'package:s1er/providers/whats_new_provider.dart';
import 'package:s1er/services/whats_new_catalog.dart';
import 'package:s1er/utils/esa_challenge.dart';
import 'package:s1er/widgets/esa_verification_dialog.dart';
import 'package:s1er/widgets/update_prompt_host.dart';
import 'package:s1er/widgets/whats_new_prompt_host.dart';

import '../helpers/test_local_data.dart';
import '../helpers/test_theme.dart';

void main() {
  group('AppPromptCoordinator', () {
    test('serializes exclusive actions by priority order and releases on error',
        () async {
      final coordinator = AppPromptCoordinator();
      final order = <String>[];
      final firstGate = Completer<void>();

      final f1 = coordinator.runExclusive<void>(
        priority: AppPromptPriority.autoVerification,
        action: () async {
          order.add('first-start');
          await firstGate.future;
          order.add('first-end');
        },
      );

      // Enqueue lower, higher, and erroring tasks while busy.
      final fWhatsNew = coordinator.runExclusive<void>(
        priority: AppPromptPriority.whatsNew,
        action: () async => order.add('whatsNew'),
      );
      final fUpdate = coordinator.runExclusive<void>(
        priority: AppPromptPriority.appUpdate,
        action: () async {
          order.add('update-throws');
          throw StateError('boom');
        },
      );
      final fManual = coordinator.runExclusive<void>(
        priority: AppPromptPriority.userInitiatedVerification,
        action: () async => order.add('manual-verify'),
      );

      expect(coordinator.isBusy, isTrue);
      await Future<void>.microtask(() {});
      expect(order, ['first-start']);

      firstGate.complete();
      await expectLater(fUpdate, throwsStateError);
      await Future.wait([f1, fManual, fWhatsNew]);

      expect(coordinator.isBusy, isFalse);
      expect(order, [
        'first-start',
        'first-end',
        'manual-verify',
        'update-throws',
        'whatsNew',
      ]);
    });
  });

  group('冷启动多弹窗联合编排', () {
    UpdateEvaluation sampleUpdateEvaluation() {
      final manifest = AppUpdateManifest.fromJson({
        'latest': '9.0.0',
        'minSupported': '0.1.0',
        'notes': '修复多项问题',
        'publishedAt': '2026-11-30',
        'channels': {
          'github': 'https://github.com/Shirolin/s1er/releases/latest',
        },
      });
      return UpdateEvaluation(
        availability: UpdateAvailability.optional,
        localVersion: '0.17.1',
        manifest: manifest,
        downloadUrl: 'https://github.com/Shirolin/s1er/releases/latest',
        canInAppDownload: false,
        shouldShowDialog: true,
      );
    }

    Future<ProviderContainer> createTestContainer() async {
      final (db, local) = await openTestLocalData();
      addTearDown(db.close);

      final container = ProviderContainer(
        overrides: [
          localDataProvider.overrideWithValue(local),
          settingsProvider.overrideWith(
            () => SettingsNotifier(
              initial: const AppSettings(),
              store: local.settings,
            ),
          ),
          packageInfoProvider.overrideWith(
            (_) async => PackageInfo(
              appName: 'S1er',
              packageName: 'dev.s1er',
              version: '0.17.1',
              buildNumber: '28',
            ),
          ),
          whatsNewCatalogProvider.overrideWithValue(
            WhatsNewCatalog(
              bundle: _EmptyAssetBundle(),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    testWidgets('验证页先打开时，升级与新功能弹窗排队不叠顶，关闭后顺次弹出', (tester) async {
      final container = await createTestContainer();
      final esaCoordinator = container.read(esaVerificationCoordinatorProvider);
      void Function(List<Cookie>)? triggerVerified;
      BuildContext? hostContext;

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: wrapWithAppTheme(
            UpdatePromptHost(
              child: WhatsNewPromptHost(
                child: Builder(
                  builder: (context) {
                    hostContext = context;
                    return const Scaffold(body: Center(child: Text('home')));
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      esaCoordinator.registerHandler((uri) {
        return showEsaVerificationDialog(
          hostContext!,
          targetUri: uri,
          isEsaCookieName: EsaChallengeDetector.isEsaCookieName,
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
            return const Center(child: Text('mock-slider'));
          },
        );
      });

      // 1. 首屏请求触发 ESA 验证页先打开。
      final verifyFuture = esaCoordinator.requestVerification(
        targetUri: Uri.parse(EsaChallengeDetector.verificationUrl),
      );
      await tester.pumpAndSettle();
      expect(find.text('mock-slider'), findsOneWidget);

      // 2. 验证进行中，升级检查和新功能同时到达：二者均不得盖在滑块上。
      container.read(updateCheckProvider.notifier).debugSetStartupPrompt(
            pendingPrompt: sampleUpdateEvaluation(),
          );
      container.read(whatsNewProvider.notifier).debugSetPendingEntries(const [
        WhatsNewEntry(
          version: '0.17.1',
          date: '2026-11-30',
          highlights: ['新增安全验证'],
        ),
      ]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('mock-slider'), findsOneWidget);
      expect(find.text('发现新版本'), findsNothing);
      expect(find.text('新功能'), findsNothing);

      // 3. 滑块验证通过关闭后，升级弹窗自动弹出（新功能继续等升级弹窗）。
      triggerVerified!([Cookie('acw_sc__v3', 'pass-token')]);
      await tester.pumpAndSettle();
      expect(await verifyFuture, isTrue);

      expect(find.text('mock-slider'), findsNothing);
      expect(find.text('发现新版本'), findsOneWidget);
      expect(find.text('新功能'), findsNothing);

      // 4. 关闭升级弹窗后，新功能弹窗自动接上弹出。
      await tester.tap(find.text('稍后提醒'));
      await tester.pumpAndSettle();

      expect(find.text('发现新版本'), findsNothing);
      expect(find.text('新功能'), findsOneWidget);
      expect(find.textContaining('新增安全验证'), findsOneWidget);
    });

    testWidgets('升级弹窗先打开时，自动触发的 ESA 验证安静排队不覆盖，关掉升级弹窗后再弹出', (tester) async {
      final container = await createTestContainer();
      final esaCoordinator = container.read(esaVerificationCoordinatorProvider);
      BuildContext? hostContext;

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: wrapWithAppTheme(
            UpdatePromptHost(
              child: WhatsNewPromptHost(
                child: Builder(
                  builder: (context) {
                    hostContext = context;
                    return const Scaffold(body: Center(child: Text('home')));
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      esaCoordinator.registerHandler((uri) {
        return showEsaVerificationDialog(
          hostContext!,
          targetUri: uri,
          isEsaCookieName: EsaChallengeDetector.isEsaCookieName,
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
              const Center(child: Text('mock-slider')),
        );
      });

      // 1. 升级弹窗先弹出。
      container.read(updateCheckProvider.notifier).debugSetStartupPrompt(
            pendingPrompt: sampleUpdateEvaluation(),
          );
      await tester.pumpAndSettle();
      expect(find.text('发现新版本'), findsOneWidget);

      // 2. 此时自动触发 ESA 验证：不得盖住升级弹窗。
      final verifyFuture = esaCoordinator.requestVerification(
        targetUri: Uri.parse(EsaChallengeDetector.verificationUrl),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('发现新版本'), findsOneWidget);
      expect(find.text('mock-slider'), findsNothing);

      // 3. 用户点「稍后提醒」关闭升级弹窗后，验证页自动弹出。
      await tester.tap(find.text('稍后提醒'));
      await tester.pumpAndSettle();

      expect(find.text('发现新版本'), findsNothing);
      expect(find.text('mock-slider'), findsOneWidget);

      // 关闭验证页完成清理。
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(await verifyFuture, isFalse);
    });

    testWidgets('有非队列 Dialog 意外叠在验证页上方时，验证完成精准移除自身路由不误 pop 栈顶', (tester) async {
      void Function(List<Cookie>)? triggerVerified;
      BuildContext? rootContext;
      List<Cookie>? result;

      await tester.pumpWidget(
        wrapWithAppTheme(
          Builder(
            builder: (context) {
              rootContext = context;
              return const Scaffold(body: Center(child: Text('home')));
            },
          ),
        ),
      );

      final future = showEsaVerificationDialog(
        rootContext!,
        targetUri: Uri.parse('${ApiConfig.baseUrl}/forum.php?mobile=2'),
        isEsaCookieName: EsaChallengeDetector.isEsaCookieName,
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
          return const Center(child: Text('mock-slider'));
        },
      ).then((value) => result = value);

      await tester.pumpAndSettle();
      expect(find.text('mock-slider'), findsOneWidget);

      // 模拟外部非队列弹窗意外叠在验证页之上。
      unawaited(
        showDialog<void>(
          context: rootContext!,
          builder: (_) => const AlertDialog(title: Text('外部弹窗')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('外部弹窗'), findsOneWidget);

      // 此时底层验证页触发自动完成：必须只移除验证页自身，保留栈顶「外部弹窗」。
      triggerVerified!([Cookie('acw_sc__v3', 'safe-route-token')]);
      await tester.pumpAndSettle();
      await future;

      expect(result?.map((c) => c.value), ['safe-route-token']);
      expect(find.text('mock-slider'), findsNothing);
      expect(find.text('外部弹窗'), findsOneWidget);
    });
  });
}

class _EmptyAssetBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async =>
      throw FlutterError('No asset for $key');
}
