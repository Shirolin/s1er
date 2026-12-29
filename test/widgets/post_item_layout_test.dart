import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/models/post.dart';
import 'package:s1er/widgets/post_item.dart';

import '../helpers/test_theme.dart';

void main() {
  testWidgets('PostItem author name is one step smaller than body',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: wrapWithAppTheme(
          PostItem(
            post: Post.fromJson({
              'pid': 'author-type-1',
              'message': 'body copy',
              'author': 'AliceAuthor',
              'authorid': '1',
              'dbdateline': '1700001000',
              'number': '1',
            }),
          ),
        ),
      ),
    );
    await tester.pump();

    final authorFinder = find.text('AliceAuthor');
    expect(authorFinder, findsOneWidget);

    final authorText = tester.widget<Text>(authorFinder);
    final theme = Theme.of(tester.element(authorFinder));
    final bodySmallSize = theme.textTheme.bodySmall?.fontSize;
    final bodyMediumSize = theme.textTheme.bodyMedium?.fontSize;

    expect(authorText.style?.fontSize, bodySmallSize);
    expect(bodySmallSize, isNotNull);
    expect(bodyMediumSize, isNotNull);
    expect(bodySmallSize!, lessThan(bodyMediumSize!));
    expect(authorText.style?.fontWeight, FontWeight.w600);
  });

  testWidgets('PostItem avoids header overflow under narrow constraints',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: wrapWithAppTheme(
          const SizedBox(
            width: 69,
            child: _NarrowPostHarness(),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byType(PostItem), findsOneWidget);
  });

  testWidgets('PostItem keeps alive after leaving ListView viewport',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        child: wrapWithAppTheme(
          ListView(
            children: [
              SizedBox(
                height: 400,
                child: PostItem(
                  post: Post.fromJson({
                    'pid': 'keep-1',
                    'message': 'heavy body',
                    'author': 'author',
                    'authorid': '1',
                    'dbdateline': '1700001000',
                    'number': '1',
                  }),
                ),
              ),
              const SizedBox(height: 800, child: Text('below')),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('heavy body'), findsOneWidget);

    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();

    // Offscreen but keep-alive: still in tree (not disposed/rebuilt from scratch).
    expect(find.text('heavy body', skipOffstage: false), findsOneWidget);
  });

  testWidgets('PostItem opens text selection sheet from menu', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: wrapWithAppTheme(
          MaterialApp(
            home: Scaffold(
              body: PostItem(
                post: Post.fromJson({
                  'pid': 'select-1',
                  'message': 'Selectable content text',
                  'author': 'author',
                  'authorid': '1',
                  'dbdateline': '1700001000',
                  'number': '1',
                }),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();

    expect(find.text('选择文字'), findsOneWidget);

    await tester.tap(find.text('选择文字'));
    await tester.pumpAndSettle();

    // Sheet header and content are displayed
    expect(find.text('选择文字'), findsWidgets);
    expect(find.text('Selectable content text'), findsWidgets);
  });

  testWidgets('PostItem shows attachment notice when metadata is unavailable',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: wrapWithAppTheme(
          PostItem(
            post: Post.fromJson({
              'pid': 'attach-guest-1',
              'message': '首楼纯文字',
              'author': 'Alice',
              'authorid': '1',
              'dbdateline': '1700001000',
              'number': '1',
              'attachment': '2',
              'attachments': null,
            }),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('本帖包含 2 个附件'), findsOneWidget);
  });

  testWidgets(
      'PostItem hides attachment notice when attachments metadata is present',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: wrapWithAppTheme(
          PostItem(
            post: Post.fromJson({
              'pid': 'attach-logged-in-1',
              'message': '首楼纯文字',
              'author': 'Alice',
              'authorid': '1',
              'dbdateline': '1700001000',
              'number': '1',
              'attachment': '2',
              'attachments': {
                '900': {
                  'aid': '900',
                  'filename': '素材.zip',
                  'attachment': '202610/13/abc.zip',
                  'url': 'https://img.stage1st.com/forum/',
                  'attachsize': '1.2 MB',
                },
              },
            }),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('本帖包含 2 个附件'), findsNothing);
    expect(find.textContaining('附件：素材.zip（1.2 MB）'), findsOneWidget);
  });
}

class _NarrowPostHarness extends StatelessWidget {
  const _NarrowPostHarness();

  @override
  Widget build(BuildContext context) {
    return PostItem(
      post: Post.fromJson({
        'pid': '1',
        'message': 'body',
        'author': 'a very long author name',
        'authorid': '1',
        'dbdateline': '1700001000',
        'number': '1',
      }),
    );
  }
}
