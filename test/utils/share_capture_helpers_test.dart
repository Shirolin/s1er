import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/models/post.dart';
import 'package:s1er/models/share_floor_data.dart';
import 'package:s1er/utils/share_capture_helpers.dart';

import '../helpers/test_theme.dart';

Post _post({
  required String message,
  String authorId = '1',
  Map<String, dynamic>? attachments,
}) {
  return Post.fromJson({
    'pid': '1',
    'message': message,
    'author': 'a',
    'authorid': authorId,
    'dbdateline': '1720000000',
    'number': '1',
    if (attachments != null) 'attachments': attachments,
  });
}

void main() {
  group('collectShareImageUrls', () {
    test('collects preview, full, and avatar urls', () {
      final floors = [
        ShareFloorData(
          post: _post(
            message: '[img]https://a/p.jpg[/img][img]https://b/p2.jpg[/img]',
          ),
          displayFloor: 1,
        ),
        ShareFloorData(
          post: _post(message: 'text only'),
          displayFloor: 2,
        ),
      ];

      final urls = collectShareImageUrls(floors);
      expect(urls, contains('https://a/p.jpg'));
      expect(urls, contains('https://b/p2.jpg'));
      expect(urls.any((url) => url.contains('avatar')), isTrue);
    });

    test('separates contentUrls and avatarUrls for preload gating', () {
      final floors = [
        ShareFloorData(
          post: _post(
            message: '[img]https://a/p.jpg[/img]',
            authorId: '1',
          ),
          displayFloor: 1,
        ),
        ShareFloorData(
          post: _post(message: 'text only', authorId: '2'),
          displayFloor: 2,
        ),
      ];

      final targets = collectShareImageTargets(floors);
      expect(targets.contentUrls, ['https://a/p.jpg']);
      expect(targets.avatarUrls.length, 2);
      expect(targets.avatarUrls.every((u) => u.contains('avatar')), isTrue);
      expect(
        shouldAbortSharePreload(totalUrls: 0, failedUrls: 0),
        isFalse,
      );
    });

    test('resolves [attachimg] urls from post attachments', () {
      final floors = [
        ShareFloorData(
          post: _post(
            message: '见图 [attachimg]42[/attachimg]',
            attachments: {
              '42': {
                'aid': '42',
                'filename': 'shot.png',
                'attachment': '2026/11/shot.png',
                'url': 'https://img.stage1st.com/forum/',
                'isimage': '1',
                'attachimg': '1',
              },
            },
          ),
          displayFloor: 1,
        ),
      ];

      expect(
        collectShareImageUrls(floors),
        contains('https://img.stage1st.com/forum/2026/11/shot.png'),
      );
    });

    test('collects unreferenced image attachment urls from post attachments',
        () {
      final floors = [
        ShareFloorData(
          post: _post(
            message: '只有文字，未嵌入附件标签',
            attachments: {
              '43': {
                'aid': '43',
                'filename': 'unreferenced.png',
                'attachment': '2026/11/unreferenced.png',
                'url': 'https://img.stage1st.com/forum/',
                'isimage': '1',
                'attachimg': '1',
              },
            },
          ),
          displayFloor: 1,
        ),
      ];

      expect(
        collectShareImageTargets(floors).contentUrls,
        contains('https://img.stage1st.com/forum/2026/11/unreferenced.png'),
      );
    });
  });

  group('shouldAbortSharePreload', () {
    test('aborts at threshold', () {
      expect(
        shouldAbortSharePreload(totalUrls: 10, failedUrls: 2),
        isFalse,
      );
      expect(
        shouldAbortSharePreload(totalUrls: 10, failedUrls: 3),
        isTrue,
      );
    });
  });

  group('scrollCaptureCoverageOk', () {
    test('accepts within tolerance', () {
      expect(
        scrollCaptureCoverageOk(
          expectedLogicalHeight: 1000,
          capturedLogicalHeight: 999,
        ),
        isTrue,
      );
      expect(
        scrollCaptureCoverageOk(
          expectedLogicalHeight: 1000,
          capturedLogicalHeight: 996,
        ),
        isFalse,
      );
    });
  });

  group('scrollCaptureIntervalsCover', () {
    test('accepts contiguous intervals covering [0, expected]', () {
      expect(
        scrollCaptureIntervalsCover(
          expectedLogicalHeight: 4000,
          intervals: const [
            (start: 0, end: 2730),
            (start: 2730, end: 4000),
          ],
        ),
        isTrue,
      );
    });

    test('accepts seam and bottom offsets within tolerance', () {
      expect(
        scrollCaptureIntervalsCover(
          expectedLogicalHeight: 4000,
          intervals: const [
            (start: 0.5, end: 2730),
            (start: 2731, end: 3998.5),
          ],
        ),
        isTrue,
      );
    });

    test('rejects clamped rewind that drops bottom even when sum equals H', () {
      expect(
        scrollCaptureIntervalsCover(
          expectedLogicalHeight: 4000,
          intervals: const [
            (start: 0, end: 2730),
            (start: 1270, end: 2540),
          ],
        ),
        isFalse,
      );
    });

    test('rejects gaps, missing top, and missing bottom', () {
      expect(
        scrollCaptureIntervalsCover(
          expectedLogicalHeight: 4000,
          intervals: const [
            (start: 0, end: 2000),
            (start: 2010, end: 4000),
          ],
        ),
        isFalse,
      );
      expect(
        scrollCaptureIntervalsCover(
          expectedLogicalHeight: 4000,
          intervals: const [
            (start: 10, end: 4000),
          ],
        ),
        isFalse,
      );
      expect(
        scrollCaptureIntervalsCover(
          expectedLogicalHeight: 4000,
          intervals: const [
            (start: 0, end: 3990),
          ],
        ),
        isFalse,
      );
      expect(
        scrollCaptureIntervalsCover(
          expectedLogicalHeight: 4000,
          intervals: const [],
        ),
        isFalse,
      );
    });
  });

  group('layout stability', () {
    test('advanceLayoutStability counts stable frames', () {
      expect(
        advanceLayoutStability(
          lastHeight: 100,
          currentHeight: 100.2,
          stableFrames: 2,
        ),
        3,
      );
      expect(
        advanceLayoutStability(
          lastHeight: 100,
          currentHeight: 110,
          stableFrames: 2,
        ),
        0,
      );
    });

    test('isLayoutStabilityReached', () {
      expect(isLayoutStabilityReached(stableFrames: 2), isFalse);
      expect(isLayoutStabilityReached(stableFrames: 3), isTrue);
    });
  });

  group('scaleDimensionsToFitPixels', () {
    test('scales down when over cap', () {
      final dims = scaleDimensionsToFitPixels(
        width: 900,
        height: 70000,
        maxPixels: 60000000,
      );
      expect(dims.width * dims.height, lessThanOrEqualTo(60000000));
      expect(dims.width, greaterThan(0));
      expect(dims.height, greaterThan(0));
    });
  });

  testWidgets('detects CircularProgressIndicator in subtree', (tester) async {
    late Element root;
    await tester.pumpWidget(
      wrapWithAppTheme(
        MaterialApp(
          home: Builder(
            builder: (context) {
              root = context as Element;
              return const Stack(
                children: [
                  CircularProgressIndicator(),
                ],
              );
            },
          ),
        ),
      ),
    );
    expect(subtreeHasLoadingIndicator(root), isTrue);
  });
}
