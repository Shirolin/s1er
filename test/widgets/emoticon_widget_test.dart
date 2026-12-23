import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:s1er/models/emoticon_catalog.dart';
import 'package:s1er/providers/image_bytes_provider.dart';
import 'package:s1er/services/http_client.dart';
import 'package:s1er/services/s1_image_bytes_service.dart';
import 'package:s1er/widgets/emoticon_widget.dart';

import '../helpers/test_theme.dart';

Uint8List _tinyPng() {
  final image = img.Image(width: 2, height: 2);
  return Uint8List.fromList(img.encodePng(image));
}

class _FakeImageBytesService extends S1ImageBytesService {
  _FakeImageBytesService(this._bytesByUrl, super.httpClient);

  final Map<String, Uint8List?> _bytesByUrl;
  final List<String> requestedUrls = [];

  @override
  Future<Uint8List?> fetchBytes(String url) async {
    requestedUrls.add(url);
    return _bytesByUrl[url];
  }
}

void main() {
  tearDown(() {
    EmoticonImage.debugResetFallbackState();
  });

  testWidgets('emoticon images are decorative for screen readers',
      (tester) async {
    final handle = tester.ensureSemantics();
    final item = EmoticonCatalog.findByCode('f:001')!;

    await tester.pumpWidget(
      wrapWithAppTheme(
        Center(child: EmoticonImage(item: item)),
      ),
    );
    await tester.pump();

    // 表情跟在正文里；带 image 语义时整楼会被读成「图片」。
    final data =
        tester.getSemantics(find.byType(EmoticonImage)).getSemanticsData();
    expect(data.flagsCollection.isImage, isFalse);

    handle.dispose();
  });

  testWidgets(
      'missing local asset invokes onAssetError and recovers via S1ImageBytesService',
      (tester) async {
    const missingPack = EmoticonPack(
      title: '测试',
      dir: 'nonexistent_pack',
      entityPrefix: 'f',
      count: 1,
    );
    const missingItem = EmoticonItem(pack: missingPack, index: 1, ext: 'png');
    final png = _tinyPng();
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final fakeService = _FakeImageBytesService(
      {missingItem.networkUrl: png},
      S1HttpClient.test(container, Dio()),
    );
    var assetErrorCalled = false;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          s1ImageBytesServiceProvider.overrideWithValue(fakeService),
        ],
        child: wrapWithAppTheme(
          Center(
            child: EmoticonImage(
              item: missingItem,
              onAssetError: () => assetErrorCalled = true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(assetErrorCalled, isTrue);
    expect(fakeService.requestedUrls, [missingItem.networkUrl]);
    expect(find.byType(Image), findsNWidgets(2));
    expect(find.text('[f:001]'), findsNothing);
  });

  testWidgets('shows entity text when both local asset and network fail',
      (tester) async {
    const missingPack = EmoticonPack(
      title: '测试',
      dir: 'nonexistent_pack',
      entityPrefix: 'f',
      count: 2,
    );
    const missingItem = EmoticonItem(pack: missingPack, index: 2, ext: 'png');
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final fakeService = _FakeImageBytesService(
      {missingItem.networkUrl: null},
      S1HttpClient.test(container, Dio()),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          s1ImageBytesServiceProvider.overrideWithValue(fakeService),
        ],
        child: wrapWithAppTheme(
          const Center(child: EmoticonImage(item: missingItem)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(fakeService.requestedUrls, [missingItem.networkUrl]);
    expect(find.text('[f:002]'), findsOneWidget);
  });
}
