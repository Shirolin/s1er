import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/models/list_density.dart';
import 'package:s1er/models/reading_record.dart';
import 'package:s1er/models/thread.dart';
import 'package:s1er/providers/reading_history_provider.dart';
import 'package:s1er/providers/settings_provider.dart';
import 'package:s1er/theme/app_theme.dart';
import 'package:s1er/widgets/thread_card.dart';

import '../helpers/test_theme.dart';

void main() {
  final sampleThread = Thread(
    tid: '100',
    subject: '???????????????????????????',
    author: '??',
    authorId: '1',
    dateline: 1700000000,
    views: 100,
    replies: 5,
    fid: '4',
    typeId: '1',
    typeName: 'NS',
  );

  Future<void> pumpCard(
    WidgetTester tester, {
    required ListDensity density,
    bool compactListFullBleed = false,
    Thread? thread,
    int? userReadAccess,
    String? selectedTypeId,
    ThreadTypeFilterCallback? onTypeFilter,
    ReadingRecord? record,
  }) async {
    final t = thread ?? sampleThread;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(
            () => SettingsNotifier(
              initial: AppSettings(
                threadListDensity: density,
                compactListFullBleed: compactListFullBleed,
              ),
            ),
          ),
          readingRecordProvider(t.tid).overrideWithValue(record),
        ],
        child: wrapWithAppTheme(
          SizedBox(
            width: 400,
            child: ThreadCard(
              thread: t,
              userReadAccess: userReadAccess,
              selectedTypeId: selectedTypeId,
              onTypeFilter: onTypeFilter,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('standard density keeps category tag on title row',
      (tester) async {
    await pumpCard(tester, density: ListDensity.standard);

    final tagTop = tester.getTopLeft(find.text('NS')).dy;
    final titleTop = tester.getTopLeft(find.text(sampleThread.subject)).dy;
    // Chip 高度随 Flutter 框架版本度量略有漂移（曾为 24，现为 28），
    // 阈值与 compact 用例一致取 12，仅约束「标签与标题同行」。
    expect((tagTop - titleTop).abs(), lessThan(12));

    final text = tester.widget<Text>(find.text(sampleThread.subject));
    expect(text.maxLines, 2);
  });

  testWidgets('compact density keeps category tag inline with title',
      (tester) async {
    await pumpCard(tester, density: ListDensity.compact);

    final tagCenter = tester.getCenter(find.text('NS')).dy;
    final titleCenter = tester.getCenter(find.text(sampleThread.subject)).dy;
    expect((tagCenter - titleCenter).abs(), lessThan(12));

    final text = tester.widget<Text>(find.text(sampleThread.subject));
    expect(text.maxLines, 1);
  });

  testWidgets('switching density rebuilds layout', (tester) async {
    final container = ProviderContainer(
      overrides: [
        settingsProvider.overrideWith(
          () => SettingsNotifier(
            initial: const AppSettings(
              threadListDensity: ListDensity.standard,
            ),
          ),
        ),
        readingRecordProvider(sampleThread.tid).overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: wrapWithAppTheme(
          SizedBox(
            width: 400,
            child: ThreadCard(thread: sampleThread),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.widget<Text>(find.text(sampleThread.subject)).maxLines,
      2,
    );

    container
        .read(settingsProvider.notifier)
        .setThreadListDensity(ListDensity.compact);
    await tester.pumpAndSettle();

    expect(
      tester.widget<Text>(find.text(sampleThread.subject)).maxLines,
      1,
    );
  });

  test('ThreadCardDensityTokens map density modes', () {
    expect(
      ThreadCardDensityTokens.forDensity(ListDensity.standard).inlineTag,
      isTrue,
    );
    expect(
      ThreadCardDensityTokens.forDensity(ListDensity.compact).inlineTag,
      isTrue,
    );
    expect(
      ThreadCardDensityTokens.forDensity(ListDensity.compact).titleMaxLines,
      1,
    );
    expect(
      ThreadCardDensityTokens.forDensity(ListDensity.compact).showProgressBar,
      isFalse,
    );
    expect(
      ThreadCardDensityTokens.forDensity(ListDensity.standard).showProgressBar,
      isTrue,
    );
    expect(
      ThreadCardDensityTokens.forDensity(ListDensity.compact).showPageChip,
      isFalse,
    );
    expect(
      ThreadCardDensityTokens.forDensity(ListDensity.compact)
          .cardPaddingVertical,
      8,
    );
    expect(
      ThreadCardDensityTokens.forDensity(ListDensity.standard).showPageChip,
      isTrue,
    );
  });

  testWidgets('compact density hides page ActionChip', (tester) async {
    final multiPageThread = sampleThread.copyWith(replies: 5000);
    await pumpCard(
      tester,
      density: ListDensity.compact,
      thread: multiPageThread,
    );

    expect(find.byType(ActionChip), findsNothing);
  });

  testWidgets('standard density keeps outlined page count button',
      (tester) async {
    final multiPageThread = sampleThread.copyWith(replies: 5000);
    await pumpCard(
      tester,
      density: ListDensity.standard,
      thread: multiPageThread,
    );

    expect(find.byType(ActionChip), findsNothing);
    final pageText = find.textContaining('页');
    expect(pageText, findsOneWidget);
    final pageMaterial = tester.widget<Material>(
      find.ancestor(of: pageText, matching: find.byType(Material)).first,
    );
    expect(pageMaterial.color, Colors.transparent);
    expect(
      find.ancestor(of: pageText, matching: find.byType(InkWell)),
      findsWidgets,
    );
  });

  testWidgets('compact density merges reading progress into reply meta',
      (tester) async {
    final record = ReadingRecord(
      tid: sampleThread.tid,
      subject: sampleThread.subject,
      author: sampleThread.author,
      fid: sampleThread.fid,
      lastReadPage: 1,
      lastReadFloor: 4,
      totalPages: 1,
      totalReplies: 5,
      perPage: 40,
      lastReadAt: 1,
      firstReadAt: 1,
    );

    await pumpCard(
      tester,
      density: ListDensity.compact,
      record: record,
    );

    expect(find.textContaining('#4'), findsOneWidget);
    expect(find.textContaining('#4/'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('standard density hides progress bar when finished',
      (tester) async {
    final record = ReadingRecord(
      tid: sampleThread.tid,
      subject: sampleThread.subject,
      author: sampleThread.author,
      fid: sampleThread.fid,
      lastReadPage: 1,
      lastReadFloor: 6,
      totalPages: 1,
      totalReplies: 5,
      perPage: 40,
      lastReadAt: 1,
      firstReadAt: 1,
    );

    await pumpCard(
      tester,
      density: ListDensity.standard,
      record: record,
    );

    expect(find.textContaining('已读'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('standard density shows 2px progress bar while reading',
      (tester) async {
    final record = ReadingRecord(
      tid: sampleThread.tid,
      subject: sampleThread.subject,
      author: sampleThread.author,
      fid: sampleThread.fid,
      lastReadPage: 1,
      lastReadFloor: 4,
      totalPages: 1,
      totalReplies: 5,
      perPage: 40,
      lastReadAt: 1,
      firstReadAt: 1,
    );

    await pumpCard(
      tester,
      density: ListDensity.standard,
      record: record,
    );

    expect(find.textContaining('#4'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    final bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.minHeight, 2);
  });

  testWidgets('reply count uses full number not abbreviation', (tester) async {
    final busyThread = sampleThread.copyWith(replies: 1723);
    await pumpCard(tester, density: ListDensity.compact, thread: busyThread);

    expect(find.textContaining('1723'), findsOneWidget);
    expect(find.textContaining('1,723'), findsNothing);
    expect(find.textContaining('1.7k'), findsNothing);
  });

  testWidgets('category pill tag toggles type filter with stadium shape',
      (tester) async {
    String? filtered;
    await pumpCard(
      tester,
      density: ListDensity.standard,
      selectedTypeId: null,
      onTypeFilter: (id) => filtered = id,
    );

    final tagMaterial = tester.widget<Material>(
      find
          .ancestor(
            of: find.text('NS'),
            matching: find.byType(Material),
          )
          .first,
    );
    expect(tagMaterial.shape, isA<StadiumBorder>());

    await tester.tap(find.text('NS'));
    await tester.pumpAndSettle();
    expect(filtered, '1');

    await pumpCard(
      tester,
      density: ListDensity.standard,
      selectedTypeId: '1',
      onTypeFilter: (id) => filtered = id,
    );

    await tester.tap(find.text('NS'));
    await tester.pumpAndSettle();
    expect(filtered, isNull);
  });

  testWidgets('category tag does not inflate single-line title card height',
      (tester) async {
    for (final density in ListDensity.values) {
      final withTag = sampleThread.copyWith(
        tid: 'height-check',
        subject: '单行标题测试',
        typeId: '1',
        typeName: '多平台',
      );
      final withoutTag = Thread(
        tid: 'height-check',
        subject: '单行标题测试',
        author: sampleThread.author,
        authorId: sampleThread.authorId,
        dateline: sampleThread.dateline,
        views: sampleThread.views,
        replies: sampleThread.replies,
        fid: sampleThread.fid,
      );

      await pumpCard(
        tester,
        density: density,
        thread: withoutTag,
      );
      final plainHeight = tester.getSize(find.byType(ThreadCard)).height;

      await pumpCard(
        tester,
        density: density,
        thread: withTag,
        onTypeFilter: (_) {},
      );
      final taggedHeight = tester.getSize(find.byType(ThreadCard)).height;

      expect(taggedHeight, plainHeight);
    }
  });

  testWidgets('compact density truncates long category tags to 4 chars',
      (tester) async {
    final longTagThread = Thread(
      tid: '101',
      subject: '???????',
      author: '??',
      authorId: '1',
      dateline: 1700000000,
      views: 100,
      replies: 5,
      fid: '4',
      typeId: '2',
      typeName: '????????????',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(
            () => SettingsNotifier(
              initial: const AppSettings(
                threadListDensity: ListDensity.compact,
              ),
            ),
          ),
          readingRecordProvider(longTagThread.tid).overrideWithValue(null),
        ],
        child: wrapWithAppTheme(
          SizedBox(
            width: 400,
            child: ThreadCard(
              thread: longTagThread,
              onTypeFilter: (_) {},
              selectedTypeId: null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('????'), findsOneWidget);
    expect(find.text('????????????'), findsNothing);
  });

  testWidgets('sticky thread uses primaryContainer and pin icon',
      (tester) async {
    final stickyThread = sampleThread.copyWith(displayOrder: 1);
    await pumpCard(
      tester,
      density: ListDensity.standard,
      thread: stickyThread,
    );

    final card = tester.widget<Card>(find.byType(Card));
    final scheme = Theme.of(tester.element(find.byType(Card))).colorScheme;
    expect(card.color, scheme.primaryContainer);
    expect(find.byIcon(Icons.push_pin), findsOneWidget);
    expect(find.textContaining('置顶'), findsNothing);
  });

  testWidgets('standard density truncates long category tags to 4 chars',
      (tester) async {
    final longTagThread = Thread(
      tid: '102',
      subject: 'subject',
      author: 'author',
      authorId: '1',
      dateline: 1700000000,
      views: 100,
      replies: 5,
      fid: '4',
      typeName: '青黑无脑不要游戏只求一战',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(
            () => SettingsNotifier(
              initial: const AppSettings(
                threadListDensity: ListDensity.standard,
              ),
            ),
          ),
          readingRecordProvider(longTagThread.tid).overrideWithValue(null),
        ],
        child: wrapWithAppTheme(
          SizedBox(
            width: 400,
            child: ThreadCard(thread: longTagThread),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('青黑无脑'), findsOneWidget);
    expect(find.text('青黑无脑不要游戏只求一战'), findsNothing);
  });

  testWidgets('compact full-bleed drops side margin and radius',
      (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpCard(
      tester,
      density: ListDensity.standard,
      compactListFullBleed: true,
    );

    final card = tester.widget<Card>(find.byType(Card).first);
    expect(card.margin, const EdgeInsets.symmetric(vertical: 5));
    final shape = card.shape as RoundedRectangleBorder;
    expect(shape.borderRadius, BorderRadius.zero);
  });

  testWidgets('full-bleed setting ignored on medium windows', (tester) async {
    tester.view.physicalSize = const Size(800, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(
            () => SettingsNotifier(
              initial: const AppSettings(compactListFullBleed: true),
            ),
          ),
          readingRecordProvider(sampleThread.tid).overrideWithValue(null),
        ],
        child: wrapWithAppTheme(
          SizedBox(
            width: 800,
            child: ThreadCard(thread: sampleThread),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final card = tester.widget<Card>(find.byType(Card).first);
    expect(
      card.margin,
      const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
    );
    final shape = card.shape as RoundedRectangleBorder;
    expect(shape.borderRadius, S1Shape.medium);
  });

  testWidgets('hides readPerm indicator when readPerm is 0', (tester) async {
    await pumpCard(
      tester,
      density: ListDensity.standard,
      thread: sampleThread.copyWith(readPerm: 0),
      userReadAccess: 10,
    );

    expect(find.byIcon(Icons.lock_outline), findsNothing);
    expect(find.byIcon(Icons.lock_open_outlined), findsNothing);
  });

  testWidgets(
      'shows unlocked readPerm stat and primary title when user has access',
      (tester) async {
    final thread = sampleThread.copyWith(readPerm: 20);
    await pumpCard(
      tester,
      density: ListDensity.compact,
      thread: thread,
      userReadAccess: 110,
    );

    expect(find.byIcon(Icons.lock_open_outlined), findsOneWidget);
    expect(find.byIcon(Icons.lock_outline), findsNothing);
    expect(find.text('20'), findsOneWidget);

    final ctx = tester.element(find.byType(ThreadCard));
    final scheme = Theme.of(ctx).colorScheme;
    final title = tester.widget<Text>(find.text(thread.subject));
    expect(title.style?.color, scheme.onSurface);
  });

  testWidgets(
      'shows locked readPerm stat in error tint and dims title when user lacks permission',
      (tester) async {
    final thread = sampleThread.copyWith(readPerm: 20);
    await pumpCard(
      tester,
      density: ListDensity.standard,
      thread: thread,
      userReadAccess: 10,
    );

    // 标题前锁图标 + 元信息行锁图标
    expect(find.byIcon(Icons.lock_outline), findsNWidgets(2));
    expect(find.text('20'), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp('需要阅读权限 20，当前权限不足')),
      findsOneWidget,
    );

    final ctx = tester.element(find.byType(ThreadCard));
    final scheme = Theme.of(ctx).colorScheme;
    final title = tester.widget<Text>(find.text(thread.subject));
    expect(title.style?.color, scheme.onSurfaceVariant);
    final permText = tester.widget<Text>(find.text('20'));
    expect(permText.style?.color, scheme.error);
  });
}
