import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/theme/app_theme.dart';
import 'package:s1er/utils/boundary_feedback.dart';
import 'package:s1er/widgets/s1_fab_layout.dart';
import 'package:s1er/widgets/s1_swipe_pagination.dart';
import 'package:s1er/widgets/s1_terminal_left_swipe.dart';
import 'package:s1er/widgets/skeleton/list_row_skeleton.dart';
import 'package:s1er/widgets/skeleton/s1_swipe_adjacent_skeleton.dart';

void main() {
  Future<void> swipeToNextPage(WidgetTester tester) async {
    final size = tester.view.physicalSize / tester.view.devicePixelRatio;
    await tester.fling(
      find.byType(PageView),
      Offset(-size.width, 0),
      2500,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> swipeToPreviousPage(WidgetTester tester) async {
    final size = tester.view.physicalSize / tester.view.devicePixelRatio;
    await tester.fling(
      find.byType(PageView),
      Offset(size.width, 0),
      2500,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Widget buildHarness({
    required int currentPage,
    required int totalPages,
    required Future<void> Function(int page) onPageChanged,
    bool enabled = true,
    bool showPagingIndicator = true,
    Key? key,
    ValueChanged<S1ScrollMetrics>? onScrollMetricsChanged,
    double contentHeight = 800,
  }) {
    return MaterialApp(
      theme: AppTheme.lightTheme('purple'),
      home: Scaffold(
        body: S1SwipePagination(
          key: key,
          currentPage: currentPage,
          totalPages: totalPages,
          enabled: enabled,
          showPagingIndicator: showPagingIndicator,
          onPageChanged: onPageChanged,
          onScrollMetricsChanged: onScrollMetricsChanged,
          pageBuilder: (context, scrollController) => ListView(
            controller: scrollController,
            children: [
              SizedBox(
                height: contentHeight,
                child: Center(child: Text('Page $currentPage')),
              ),
            ],
          ),
        ),
      ),
    );
  }

  testWidgets('S1SwipePagination hides PageView when only one page',
      (tester) async {
    await tester.pumpWidget(
      buildHarness(
        currentPage: 1,
        totalPages: 1,
        onPageChanged: (_) async {},
      ),
    );

    expect(find.byType(PageView), findsNothing);
    expect(find.text('Page 1'), findsOneWidget);
  });

  testWidgets('S1SwipePagination shows PageView for multiple pages',
      (tester) async {
    await tester.pumpWidget(
      buildHarness(
        currentPage: 2,
        totalPages: 5,
        onPageChanged: (_) async {},
      ),
    );

    expect(find.byType(PageView), findsOneWidget);
    expect(find.text('Page 2'), findsOneWidget);
  });

  testWidgets('S1SwipePagination adjacent slots show skeleton on page surface',
      (tester) async {
    await tester.pumpWidget(
      buildHarness(
        currentPage: 2,
        totalPages: 5,
        onPageChanged: (_) async {},
      ),
    );
    await tester.pump();

    // 拖到一半，让相邻槽进入 viewport 并完成构建。
    final size = tester.view.physicalSize / tester.view.devicePixelRatio;
    await tester.drag(
      find.byType(PageView),
      Offset(-size.width * 0.4, 0),
      touchSlopX: S1SwipePagination.resolveHorizontalTouchSlop(null) + 2,
    );
    await tester.pump();

    expect(find.byType(S1SwipeAdjacentSkeleton), findsAtLeastNWidgets(1));
    expect(find.byType(ListRowSkeleton), findsWidgets);

    final scheme = AppTheme.lightTheme('purple').colorScheme;
    final pageColor = S1Surface.page(scheme);
    final skeletonRoot = tester.widget<ColoredBox>(
      find
          .descendant(
            of: find.byType(S1SwipeAdjacentSkeleton).first,
            matching: find.byType(ColoredBox),
          )
          .first,
    );
    expect(skeletonRoot.color, pageColor);
    expect(skeletonRoot.color, isNot(scheme.surface));
  });

  testWidgets(
      'S1SwipePagination first page hides prev-slot skeleton when dragging right',
      (tester) async {
    await tester.pumpWidget(
      buildHarness(
        currentPage: 1,
        totalPages: 5,
        onPageChanged: (_) async {},
      ),
    );
    await tester.pump();

    final size = tester.view.physicalSize / tester.view.devicePixelRatio;
    await tester.drag(
      find.byType(PageView),
      Offset(size.width * 0.4, 0),
      touchSlopX: S1SwipePagination.resolveHorizontalTouchSlop(null) + 2,
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey('s1-swipe-slot-skeleton-0')),
      findsNothing,
    );
  });

  testWidgets(
      'S1SwipePagination last page hides next-slot skeleton when dragging left',
      (tester) async {
    await tester.pumpWidget(
      buildHarness(
        currentPage: 5,
        totalPages: 5,
        onPageChanged: (_) async {},
      ),
    );
    await tester.pump();

    final size = tester.view.physicalSize / tester.view.devicePixelRatio;
    await tester.drag(
      find.byType(PageView),
      Offset(-size.width * 0.4, 0),
      touchSlopX: S1SwipePagination.resolveHorizontalTouchSlop(null) + 2,
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey('s1-swipe-slot-skeleton-2')),
      findsNothing,
    );
  });

  testWidgets('S1SwipePagination right swipe requests previous page',
      (tester) async {
    int? requestedPage;

    await tester.pumpWidget(
      buildHarness(
        currentPage: 3,
        totalPages: 5,
        onPageChanged: (page) async {
          requestedPage = page;
        },
      ),
    );
    await tester.pump();

    await swipeToPreviousPage(tester);

    expect(requestedPage, 2);
  });

  testWidgets(
      'S1SwipePagination drag right requests previous page with nested ListView',
      (tester) async {
    int? requestedPage;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme('purple'),
        home: Scaffold(
          body: S1SwipePagination(
            currentPage: 3,
            totalPages: 5,
            onPageChanged: (page) async {
              requestedPage = page;
            },
            pageBuilder: (context, scrollController) => RefreshIndicator(
              onRefresh: () async {},
              child: ListView.builder(
                controller: scrollController,
                itemCount: 30,
                itemBuilder: (context, index) =>
                    ListTile(title: Text('Item $index')),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // Scroll list down first (common real-world state)
    await tester.drag(find.byType(ListView), const Offset(0, -400));
    await tester.pump();

    final size = tester.view.physicalSize / tester.view.devicePixelRatio;
    await tester.fling(
      find.byType(PageView),
      Offset(size.width, 0),
      2500,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(requestedPage, 2);
  });

  testWidgets('S1SwipePagination left swipe requests next page',
      (tester) async {
    int? requestedPage;

    await tester.pumpWidget(
      buildHarness(
        currentPage: 2,
        totalPages: 5,
        onPageChanged: (page) async {
          requestedPage = page;
        },
      ),
    );
    await tester.pump();

    await swipeToNextPage(tester);

    expect(requestedPage, 3);
  });

  testWidgets(
      'S1SwipePagination right swipe on first page does not request page',
      (tester) async {
    var requestCount = 0;

    await tester.pumpWidget(
      buildHarness(
        currentPage: 1,
        totalPages: 5,
        onPageChanged: (_) async {
          requestCount++;
        },
      ),
    );
    await tester.pump();

    final size = tester.view.physicalSize / tester.view.devicePixelRatio;
    await tester.fling(
      find.byType(PageView),
      Offset(size.width, 0),
      2500,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(requestCount, 0);
  });

  testWidgets('S1SwipePagination left swipe on last page does not request page',
      (tester) async {
    var requestCount = 0;

    await tester.pumpWidget(
      buildHarness(
        currentPage: 5,
        totalPages: 5,
        onPageChanged: (_) async {
          requestCount++;
        },
      ),
    );
    await tester.pump();

    await swipeToNextPage(tester);

    expect(requestCount, 0);
  });

  testWidgets('S1SwipePagination reports boundary on last-page overscroll',
      (tester) async {
    final edges = <BoundaryEdge>[];
    var now = DateTime(2026, 7, 23, 12);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme('purple'),
        home: Scaffold(
          body: S1SwipePagination(
            currentPage: 5,
            totalPages: 5,
            onPageChanged: (_) async {},
            onBoundaryHit: edges.add,
            boundaryFeedback: BoundaryFeedbackController(
              clock: () => now,
              onHaptic: () {},
              onShowMessage: (_, __) {},
            ),
            pageBuilder: (context, scrollController) => ListView(
              controller: scrollController,
              children: const [
                SizedBox(height: 800, child: Center(child: Text('Page 5'))),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final size = tester.view.physicalSize / tester.view.devicePixelRatio;
    // Drag past the clamp so PageView emits overscroll at last page.
    await tester.drag(
      find.byType(PageView),
      Offset(-size.width * 0.35, 0),
      touchSlopX: S1SwipePagination.resolveHorizontalTouchSlop(null) + 2,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(edges, isNotEmpty);
    expect(edges.first, BoundaryEdge.lastPage);
  });

  testWidgets('last-page left swipe refreshes on the first gesture',
      (tester) async {
    var refreshCount = 0;
    final messages = <String>[];

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme('purple'),
        home: Scaffold(
          body: S1SwipePagination(
            currentPage: 5,
            totalPages: 5,
            onPageChanged: (_) async {},
            onTerminalRefresh: () async {
              refreshCount++;
            },
            boundaryFeedback: BoundaryFeedbackController(
              onHaptic: () {},
              onShowMessage: (_, message) => messages.add(message),
            ),
            pageBuilder: (context, scrollController) => ListView(
              controller: scrollController,
              children: const [
                SizedBox(height: 800, child: Center(child: Text('Page 5'))),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final size = tester.view.physicalSize / tester.view.devicePixelRatio;
    await tester.drag(
      find.byType(PageView),
      Offset(-size.width * 0.35, 0),
      touchSlopX: S1SwipePagination.resolveHorizontalTouchSlop(null) + 2,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(refreshCount, 1);
    expect(messages, isEmpty);
  });

  testWidgets('single-page thread with onTerminalRefresh has no PageView',
      (tester) async {
    var refreshCount = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme('purple'),
        home: Scaffold(
          body: S1SwipePagination(
            currentPage: 1,
            totalPages: 1,
            onPageChanged: (_) async {},
            onTerminalRefresh: () async {
              refreshCount++;
            },
            boundaryFeedback: BoundaryFeedbackController(
              onHaptic: () {},
              onShowMessage: (_, __) {},
            ),
            pageBuilder: (context, scrollController) => ListView(
              controller: scrollController,
              children: const [
                SizedBox(height: 800, child: Center(child: Text('Page 1'))),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(PageView), findsNothing);
    expect(find.byType(S1TerminalLeftSwipe), findsOneWidget);

    final controller =
        tester.widget<ListView>(find.byType(ListView)).controller!;
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();

    await tester.drag(find.byType(ListView), const Offset(-80, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(refreshCount, 1);
  });

  testWidgets(
      'single-page left swipe does not refresh before reaching the bottom',
      (tester) async {
    var refreshCount = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme('purple'),
        home: Scaffold(
          body: S1SwipePagination(
            currentPage: 1,
            totalPages: 1,
            onPageChanged: (_) async {},
            onTerminalRefresh: () async {
              refreshCount++;
            },
            boundaryFeedback: BoundaryFeedbackController(
              onHaptic: () {},
              onShowMessage: (_, __) {},
            ),
            pageBuilder: (context, scrollController) => ListView(
              controller: scrollController,
              children: const [
                SizedBox(height: 2000, child: Center(child: Text('Page 1'))),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(PageView), findsNothing);

    final controller =
        tester.widget<ListView>(find.byType(ListView)).controller!;
    expect(controller.offset, 0);
    expect(controller.position.maxScrollExtent, greaterThan(1));

    await tester.drag(find.byType(ListView), const Offset(-80, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(refreshCount, 0);
  });

  testWidgets('single-page right swipe at bottom does not refresh',
      (tester) async {
    var refreshCount = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme('purple'),
        home: Scaffold(
          body: S1SwipePagination(
            currentPage: 1,
            totalPages: 1,
            onPageChanged: (_) async {},
            onTerminalRefresh: () async {
              refreshCount++;
            },
            boundaryFeedback: BoundaryFeedbackController(
              onHaptic: () {},
              onShowMessage: (_, __) {},
            ),
            pageBuilder: (context, scrollController) => ListView(
              controller: scrollController,
              children: const [
                SizedBox(height: 800, child: Center(child: Text('Page 1'))),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final controller =
        tester.widget<ListView>(find.byType(ListView)).controller!;
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();

    await tester.drag(find.byType(ListView), const Offset(80, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(refreshCount, 0);
  });

  testWidgets(
      'first-page right swipe does not refresh even with onTerminalRefresh',
      (tester) async {
    var refreshCount = 0;
    var pageRequests = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme('purple'),
        home: Scaffold(
          body: S1SwipePagination(
            currentPage: 1,
            totalPages: 3,
            onPageChanged: (_) async {
              pageRequests++;
            },
            onTerminalRefresh: () async {
              refreshCount++;
            },
            boundaryFeedback: BoundaryFeedbackController(
              onHaptic: () {},
              onShowMessage: (_, __) {},
            ),
            pageBuilder: (context, scrollController) => ListView(
              controller: scrollController,
              children: const [
                SizedBox(height: 800, child: Center(child: Text('Page 1'))),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final size = tester.view.physicalSize / tester.view.devicePixelRatio;
    await tester.drag(
      find.byType(PageView),
      Offset(size.width * 0.35, 0),
      touchSlopX: S1SwipePagination.resolveHorizontalTouchSlop(null) + 2,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(refreshCount, 0);
    expect(pageRequests, 0);
  });

  testWidgets('S1SwipePagination shows loading bar while paging',
      (tester) async {
    final completer = Completer<void>();

    await tester.pumpWidget(
      buildHarness(
        currentPage: 2,
        totalPages: 5,
        onPageChanged: (_) => completer.future,
      ),
    );
    await tester.pump();

    final size = tester.view.physicalSize / tester.view.devicePixelRatio;
    await tester.fling(
      find.byType(PageView),
      Offset(-size.width, 0),
      2500,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    completer.complete();
    await tester.pumpAndSettle();
  });

  testWidgets(
      'S1SwipePagination can hide paging indicator for parent-owned loading UI',
      (tester) async {
    final completer = Completer<void>();

    await tester.pumpWidget(
      buildHarness(
        currentPage: 2,
        totalPages: 5,
        showPagingIndicator: false,
        onPageChanged: (_) => completer.future,
      ),
    );
    await tester.pump();

    final size = tester.view.physicalSize / tester.view.devicePixelRatio;
    await tester.fling(
      find.byType(PageView),
      Offset(-size.width, 0),
      2500,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(LinearProgressIndicator), findsNothing);

    completer.complete();
    await tester.pumpAndSettle();
  });

  testWidgets(
      'syncAfterExternalPageChange during swipe paging does not clear loading bar',
      (tester) async {
    final completer = Completer<void>();
    final key = GlobalKey<S1SwipePaginationState>();

    await tester.pumpWidget(
      buildHarness(
        key: key,
        currentPage: 2,
        totalPages: 5,
        onPageChanged: (_) async {
          key.currentState!.syncAfterExternalPageChange();
          return completer.future;
        },
      ),
    );
    await tester.pump();

    final size = tester.view.physicalSize / tester.view.devicePixelRatio;
    await tester.fling(
      find.byType(PageView),
      Offset(-size.width, 0),
      2500,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    completer.complete();
    await tester.pumpAndSettle();
  });

  testWidgets(
      'S1SwipePagination resets scroll when currentPage changes externally',
      (tester) async {
    final key = GlobalKey<S1SwipePaginationState>();
    var currentPage = 1;

    Widget build() {
      return MaterialApp(
        theme: AppTheme.lightTheme('purple'),
        home: Scaffold(
          body: Column(
            children: [
              Expanded(
                child: S1SwipePagination(
                  key: key,
                  currentPage: currentPage,
                  totalPages: 5,
                  onPageChanged: (_) async {},
                  pageBuilder: (context, scrollController) => ListView.builder(
                    controller: scrollController,
                    itemCount: 30,
                    itemBuilder: (context, index) => SizedBox(
                      height: 50,
                      child: Text('P$currentPage-$index'),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    await tester.pumpWidget(build());
    await tester.pumpAndSettle();

    tester.widget<ListView>(find.byType(ListView)).controller!.jumpTo(400);
    await tester.pump();

    currentPage = 2;
    await tester.pumpWidget(build());
    await tester.pumpAndSettle();

    expect(
      tester.widget<ListView>(find.byType(ListView)).controller!.offset,
      0,
    );
  });

  testWidgets('S1SwipePagination exposes scrollToTop', (tester) async {
    final key = GlobalKey<S1SwipePaginationState>();

    await tester.pumpWidget(
      buildHarness(
        key: key,
        currentPage: 2,
        totalPages: 5,
        onPageChanged: (_) async {},
      ),
    );
    await tester.pump();

    final state = key.currentState!;
    final controller =
        tester.widget<ListView>(find.byType(ListView)).controller!;
    controller.jumpTo(500);
    await tester.pump();

    unawaited(state.scrollToTop());
    await tester.pumpAndSettle();

    expect(controller.offset, 0);
  });

  testWidgets('S1SwipePagination exposes scrollToBottom', (tester) async {
    final key = GlobalKey<S1SwipePaginationState>();

    await tester.pumpWidget(
      buildHarness(
        key: key,
        currentPage: 2,
        totalPages: 5,
        onPageChanged: (_) async {},
      ),
    );
    await tester.pump();

    final state = key.currentState!;
    final controller =
        tester.widget<ListView>(find.byType(ListView)).controller!;
    expect(controller.offset, 0);

    unawaited(state.scrollToBottom());
    await tester.pumpAndSettle();

    expect(controller.offset, controller.position.maxScrollExtent);
  });

  testWidgets('S1SwipePagination reports maxScrollExtent in metrics',
      (tester) async {
    S1ScrollMetrics? lastMetrics;

    await tester.pumpWidget(
      buildHarness(
        currentPage: 1,
        totalPages: 1,
        contentHeight: 2000,
        onPageChanged: (_) async {},
        onScrollMetricsChanged: (m) => lastMetrics = m,
      ),
    );
    await tester.pumpAndSettle();

    expect(lastMetrics, isNotNull);
    expect(lastMetrics!.maxScrollExtent, greaterThan(0));

    final controller =
        tester.widget<ListView>(find.byType(ListView)).controller!;
    controller.jumpTo(200);
    await tester.pump();

    expect(lastMetrics!.offset, 200);
    expect(lastMetrics!.maxScrollExtent, controller.position.maxScrollExtent);
  });

  testWidgets(
      'S1SwipePagination external jump to last page still allows previous swipe',
      (tester) async {
    final key = GlobalKey<S1SwipePaginationState>();
    var currentPage = 1;
    int? requestedPage;

    Widget build() {
      return MaterialApp(
        theme: AppTheme.lightTheme('purple'),
        home: Scaffold(
          body: S1SwipePagination(
            key: key,
            currentPage: currentPage,
            totalPages: 5,
            onPageChanged: (page) async {
              requestedPage = page;
              currentPage = page;
            },
            pageBuilder: (context, scrollController) => ListView(
              controller: scrollController,
              children: [
                SizedBox(
                  height: 800,
                  child: Center(child: Text('Page $currentPage')),
                ),
              ],
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(build());
    await tester.pumpAndSettle();

    currentPage = 5;
    await tester.pumpWidget(build());
    await tester.pumpAndSettle();
    key.currentState!.syncAfterExternalPageChange();
    await tester.pumpAndSettle();

    expect(find.text('Page 5'), findsOneWidget);

    requestedPage = null;
    await swipeToPreviousPage(tester);
    expect(requestedPage, 4);
  });

  testWidgets(
      'S1SwipePagination does not emit zero metrics after external page change',
      (tester) async {
    final key = GlobalKey<S1SwipePaginationState>();
    var currentPage = 1;
    final metrics = <S1ScrollMetrics>[];

    Widget build() {
      return MaterialApp(
        theme: AppTheme.lightTheme('purple'),
        home: Scaffold(
          body: S1SwipePagination(
            key: key,
            currentPage: currentPage,
            totalPages: 5,
            onPageChanged: (_) async {},
            onScrollMetricsChanged: metrics.add,
            pageBuilder: (context, scrollController) => ListView.builder(
              controller: scrollController,
              itemCount: 30,
              itemBuilder: (context, index) => SizedBox(
                height: 50,
                child: Text('P$currentPage-$index'),
              ),
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(build());
    await tester.pumpAndSettle();
    metrics.clear();

    currentPage = 2;
    await tester.pumpWidget(build());
    await tester.pumpAndSettle();
    key.currentState!.syncAfterExternalPageChange();
    await tester.pumpAndSettle();

    expect(metrics, isNotEmpty);
    expect(
      metrics.any((m) => m.viewportDimension > 0 && m.maxScrollExtent > 0),
      isTrue,
    );
  });

  testWidgets(
      'S1SwipePagination prefers vertical scroll on diagonal downward swipe',
      (tester) async {
    var requestedPages = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme('purple'),
        builder: (context, child) => MediaQuery(
          // 模拟常见 Android 机型较低的系统 touchSlop（8dp）。
          data: MediaQuery.of(context).copyWith(
            gestureSettings: const DeviceGestureSettings(touchSlop: 8),
          ),
          child: child!,
        ),
        home: Scaffold(
          body: S1SwipePagination(
            currentPage: 2,
            totalPages: 5,
            onPageChanged: (_) async {
              requestedPages++;
            },
            pageBuilder: (context, scrollController) => ListView.builder(
              controller: scrollController,
              itemCount: 40,
              itemBuilder: (context, index) => SizedBox(
                height: 60,
                child: Text('Row $index'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 模拟单手拇指弧线下滑：起手先略偏左（超过 8dp，未达 36dp），再继续斜向下滑。
    final center = tester.getCenter(find.byType(PageView));
    final gesture = await tester.startGesture(center);
    await gesture.moveBy(const Offset(-12, -10));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(const Offset(-10, -24));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(const Offset(-6, -120));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.up();
    await tester.pumpAndSettle();

    final controller =
        tester.widget<ListView>(find.byType(ListView)).controller!;
    expect(requestedPages, 0);
    expect(controller.offset, greaterThan(50));
  });

  testWidgets(
      'S1SwipePagination snaps back on short low-velocity horizontal graze',
      (tester) async {
    var requestedPages = 0;

    await tester.pumpWidget(
      buildHarness(
        currentPage: 2,
        totalPages: 5,
        onPageChanged: (_) async {
          requestedPages++;
        },
      ),
    );
    await tester.pumpAndSettle();

    // 轻微横蹭刚越过横向 touchSlop 后低速松手（低于 swipeMinFlingVelocity）。
    await tester.fling(
      find.byType(PageView),
      const Offset(-50, 0),
      200,
    );
    await tester.pumpAndSettle();

    expect(requestedPages, 0);
    final pageController =
        tester.widget<PageView>(find.byType(PageView)).controller!;
    expect(pageController.page?.round(), 1);
  });

  testWidgets(
      'S1SwipePagination restores original touchSlop inside slot content',
      (tester) async {
    double? innerTouchSlop;
    double? pageViewTouchSlop;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme('purple'),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            gestureSettings: const DeviceGestureSettings(touchSlop: 8),
          ),
          child: child!,
        ),
        home: Scaffold(
          body: S1SwipePagination(
            currentPage: 2,
            totalPages: 5,
            onPageChanged: (_) async {},
            pageBuilder: (context, scrollController) {
              innerTouchSlop = MediaQuery.of(context).gestureSettings.touchSlop;
              return ListView(
                controller: scrollController,
                children: const [SizedBox(height: 800)],
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final pageViewContext = tester.element(find.byType(PageView));
    pageViewTouchSlop =
        MediaQuery.of(pageViewContext).gestureSettings.touchSlop;

    expect(pageViewTouchSlop, S1SwipePagination.minHorizontalTouchSlop);
    expect(innerTouchSlop, 8);
  });

  testWidgets(
      'S1SwipePagination turns page on short fast flick without dragging half screen',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final requestedPages = <int>[];
    var currentPage = 2;

    Widget build() => MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              gestureSettings: const DeviceGestureSettings(touchSlop: 8),
            ),
            child: child!,
          ),
          home: Scaffold(
            body: S1SwipePagination(
              currentPage: currentPage,
              totalPages: 5,
              onPageChanged: (page) async {
                requestedPages.add(page);
                currentPage = page;
              },
              pageBuilder: (context, scrollController) => ListView(
                controller: scrollController,
                children: [
                  SizedBox(
                    height: 1200,
                    child: Center(child: Text('Page $currentPage')),
                  ),
                ],
              ),
            ),
          ),
        );

    await tester.pumpWidget(build());
    await tester.pumpAndSettle();

    // 短距快甩约 95dp（< 1/4 屏宽），无需拖过半屏即可翻到下一页。
    await tester.fling(
      find.byType(PageView),
      const Offset(-95, 0),
      750,
    );
    await tester.pumpAndSettle();
    await tester.pumpWidget(build());
    await tester.pumpAndSettle();

    expect(requestedPages, [3]);

    // 反向短距快甩翻回上一页。
    await tester.fling(
      find.byType(PageView),
      const Offset(95, 0),
      750,
    );
    await tester.pumpAndSettle();
    await tester.pumpWidget(build());
    await tester.pumpAndSettle();

    expect(requestedPages, [3, 2]);
  });

  testWidgets(
      'S1SwipePagination allows canceling swipe after dragging past halfway before release',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    var requestedPages = 0;

    await tester.pumpWidget(
      buildHarness(
        currentPage: 2,
        totalPages: 5,
        onPageChanged: (_) async {
          requestedPages++;
        },
      ),
    );
    await tester.pumpAndSettle();

    final center = tester.getCenter(find.byType(PageView));
    final gesture = await tester.startGesture(center);
    // 先拖过 70% 屏宽（远超半屏），手指不松开时不应提前触发翻页。
    await gesture.moveBy(const Offset(-40, 0));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(const Offset(-240, 0));
    await tester.pump(const Duration(milliseconds: 100));

    expect(requestedPages, 0);
    expect(find.byType(LinearProgressIndicator), findsNothing);

    // 往回拖回中心半屏以内再松手，应弹回中心槽并取消翻页。
    await gesture.moveBy(const Offset(160, 0));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(requestedPages, 0);
    final pageController =
        tester.widget<PageView>(find.byType(PageView)).controller!;
    expect(pageController.page?.round(), 1);
  });

  testWidgets(
      'S1SwipePagination allows canceling swipe past halfway with reverse flick',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    var requestedPages = 0;

    await tester.pumpWidget(
      buildHarness(
        currentPage: 2,
        totalPages: 5,
        onPageChanged: (_) async {
          requestedPages++;
        },
      ),
    );
    await tester.pumpAndSettle();

    final center = tester.getCenter(find.byType(PageView));
    final gesture = await tester.startGesture(center);
    // 拖过 65% 屏宽后，在未松手时反向快速回甩（松手位置仍位于半屏外，靠反向动量投影撤回）。
    await gesture.moveBy(
      const Offset(-40, 0),
      timeStamp: const Duration(milliseconds: 16),
    );
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(
      const Offset(-250, 0),
      timeStamp: const Duration(milliseconds: 32),
    );
    await tester.pump(const Duration(milliseconds: 120));
    await gesture.moveBy(
      const Offset(16, 0),
      timeStamp: const Duration(milliseconds: 152),
    );
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(
      const Offset(16, 0),
      timeStamp: const Duration(milliseconds: 168),
    );
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(
      const Offset(16, 0),
      timeStamp: const Duration(milliseconds: 184),
    );
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.up(timeStamp: const Duration(milliseconds: 200));
    await tester.pumpAndSettle();

    expect(requestedPages, 0);
    final pageController =
        tester.widget<PageView>(find.byType(PageView)).controller!;
    expect(pageController.page?.round(), 1);
  });

  testWidgets(
      'S1SwipePagination immediately scrolls vertically on first swipe after long-drag page turn',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    var currentPage = 2;

    Widget build() => MaterialApp(
          theme: AppTheme.lightTheme('purple'),
          home: Scaffold(
            body: S1SwipePagination(
              currentPage: currentPage,
              totalPages: 5,
              onPageChanged: (page) async {
                currentPage = page;
              },
              pageBuilder: (context, scrollController) => ListView.builder(
                controller: scrollController,
                itemCount: 40,
                itemBuilder: (context, index) => SizedBox(
                  height: 60,
                  child: Text('P$currentPage-$index'),
                ),
              ),
            ),
          ),
        );

    await tester.pumpWidget(build());
    await tester.pumpAndSettle();

    // 长距拖拽过半屏松手完成翻页。
    final center = tester.getCenter(find.byType(PageView));
    final drag = await tester.startGesture(center);
    await drag.moveBy(const Offset(-40, 0));
    await tester.pump(const Duration(milliseconds: 16));
    await drag.moveBy(const Offset(-230, 0));
    await tester.pump(const Duration(milliseconds: 50));
    await drag.up();
    await tester.pumpAndSettle();
    await tester.pumpWidget(build());
    await tester.pumpAndSettle();

    expect(currentPage, 3);

    // 翻页完成后第一次纯竖滑必须立即滚动列表，不被 PageView 吸收（#68 回归）。
    await tester.drag(find.byType(PageView), const Offset(0, -240));
    await tester.pumpAndSettle();

    final controller =
        tester.widget<ListView>(find.byType(ListView)).controller!;
    expect(controller.offset, greaterThan(50));
  });
}
