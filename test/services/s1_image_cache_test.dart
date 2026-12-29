import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:s1er/config/constants.dart';
import 'package:s1er/services/s1_image_cache.dart';
import 'package:s1er/widgets/image_viewer.dart';

import '../helpers/memory_cache_info_repository.dart';

class _MidEvictionDeleteDirectory implements Directory {
  _MidEvictionDeleteDirectory(this._inner, this._fileToDeleteMidStream);

  final Directory _inner;
  final File _fileToDeleteMidStream;

  @override
  String get path => _inner.path;

  @override
  Future<bool> exists() => _inner.exists();

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) async* {
    var sawTarget = false;
    await for (final entity
        in _inner.list(recursive: recursive, followLinks: followLinks)) {
      if (sawTarget && await _fileToDeleteMidStream.exists()) {
        await _fileToDeleteMidStream.delete();
      }
      if (entity.path == _fileToDeleteMidStream.path) {
        sawTarget = true;
      }
      yield entity;
    }
    if (sawTarget && await _fileToDeleteMidStream.exists()) {
      await _fileToDeleteMidStream.delete();
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    S1ImageCache.debugResetEvictionScheduler();
    S1ImageCache.debugSetManager(null);
    S1ImageCache.debugSetCacheDirectory(null);
    S1ImageCache.debugResetMaxCacheBytes();
  });

  group('S1ImageCache.formatSize', () {
    test('formats bytes / KB / MB', () {
      expect(S1ImageCache.formatSize(0), '0 B');
      expect(S1ImageCache.formatSize(512), '512 B');
      expect(S1ImageCache.formatSize(2048), '2.0 KB');
      expect(S1ImageCache.formatSize(3 * 1024 * 1024), '3.0 MB');
    });

    test('formatLimit reflects configured cap', () {
      expect(
        S1ImageCache.formatLimit(),
        '${S1Constants.defaultImageCacheLimitMb}.0 MB',
      );
    });

    test('setMaxCacheBytes updates formatLimit', () {
      S1ImageCache.setMaxCacheBytes(100 * 1024 * 1024);
      expect(S1ImageCache.formatLimit(), '100.0 MB');
    });
  });

  group('S1ImageCache.extensionFromUrl', () {
    test('extracts common extensions', () {
      expect(
        S1ImageCache.extensionFromUrl('https://a.example/x/y.jpg'),
        'jpg',
      );
      expect(
        S1ImageCache.extensionFromUrl('https://a.example/x/y.PNG?q=1'),
        'png',
      );
    });

    test('returns null for missing or odd paths', () {
      expect(S1ImageCache.extensionFromUrl('https://a.example/x/y'), isNull);
      expect(
        S1ImageCache.extensionFromUrl('https://a.example/x/y.toolongext'),
        isNull,
      );
    });
  });

  group('S1ImageCache put/get/clear', () {
    test('round-trips bytes through CacheManager and clears', () async {
      final manager = createMemoryImageCacheManager('s1ImageCacheMemoryTest');
      addTearDown(() async {
        await manager.dispose();
      });
      S1ImageCache.debugSetManager(manager);

      const url = 'https://example.com/pic.jpg';
      final bytes = Uint8List.fromList([1, 2, 3, 4, 5]);

      await S1ImageCache.putBytes(url, bytes);
      final loaded = await S1ImageCache.getBytes(url);
      expect(loaded, bytes);

      var cleared = false;
      await S1ImageCache.clear(clearMemoryLru: () => cleared = true);
      expect(cleared, isTrue);

      final afterClear = await S1ImageCache.getBytes(url);
      expect(afterClear, isNull);
    });
  });

  test('ImageViewer.clearMemoryCache is safe to call', () {
    ImageViewer.clearMemoryCache();
  });

  group('S1ImageCache.evictIfNeeded', () {
    Future<File> writeCachedFile(
      Directory dir,
      String name,
      int sizeBytes,
      DateTime modified,
    ) async {
      final file = File(p.join(dir.path, name));
      await file.writeAsBytes(Uint8List(sizeBytes));
      await file.setLastModified(modified);
      return file;
    }

    test('evicts oldest files first until within byte budget', () async {
      final tempDir = await Directory.systemTemp.createTemp('s1_cache_evict_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final baseTime = DateTime.utc(2026, 1, 1, 12, 0, 0);
      final oldest = await writeCachedFile(
        tempDir,
        'oldest.jpg',
        100,
        baseTime,
      );
      final middle = await writeCachedFile(
        tempDir,
        'middle.jpg',
        100,
        baseTime.add(const Duration(minutes: 1)),
      );
      final newest = await writeCachedFile(
        tempDir,
        'newest.jpg',
        100,
        baseTime.add(const Duration(minutes: 2)),
      );

      S1ImageCache.debugSetCacheDirectory(tempDir);
      S1ImageCache.setMaxCacheBytes(150);

      await S1ImageCache.evictIfNeeded();

      expect(await oldest.exists(), isFalse);
      expect(await middle.exists(), isFalse);
      expect(await newest.exists(), isTrue);
      expect(await S1ImageCache.approximateSizeBytes(), 100);
    });

    test('exits early without deleting files when under budget', () async {
      final tempDir = await Directory.systemTemp.createTemp('s1_cache_under_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final baseTime = DateTime.utc(2026, 1, 1, 12, 0, 0);
      final first = await writeCachedFile(
        tempDir,
        'a.jpg',
        100,
        baseTime,
      );
      final second = await writeCachedFile(
        tempDir,
        'b.jpg',
        100,
        baseTime.add(const Duration(minutes: 1)),
      );

      S1ImageCache.debugSetCacheDirectory(tempDir);
      S1ImageCache.setMaxCacheBytes(200);

      await S1ImageCache.evictIfNeeded();

      expect(await first.exists(), isTrue);
      expect(await second.exists(), isTrue);
    });

    test('handles a file disappearing mid-eviction without throwing', () async {
      final tempDir = await Directory.systemTemp.createTemp('s1_cache_race_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final baseTime = DateTime.utc(2026, 1, 1, 12, 0, 0);
      final vanished = await writeCachedFile(
        tempDir,
        'vanished.jpg',
        100,
        baseTime,
      );
      final secondOldest = await writeCachedFile(
        tempDir,
        'second.jpg',
        100,
        baseTime.add(const Duration(minutes: 1)),
      );
      final newest = await writeCachedFile(
        tempDir,
        'newest.jpg',
        100,
        baseTime.add(const Duration(minutes: 2)),
      );

      S1ImageCache.debugSetCacheDirectory(
        _MidEvictionDeleteDirectory(tempDir, vanished),
      );
      S1ImageCache.setMaxCacheBytes(100);

      await S1ImageCache.evictIfNeeded();

      expect(await vanished.exists(), isFalse);
      expect(await secondOldest.exists(), isFalse);
      expect(await newest.exists(), isTrue);
    });

    test(
      'benchmark: evicts 500 files over budget without blocking the event loop',
      () async {
        final tempDir =
            await Directory.systemTemp.createTemp('s1_cache_bench_');
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        const fileCount = S1ImageCache.maxNrOfCacheObjects;
        const fileSize = 1024;
        const keepCount = 100;
        const budgetBytes = keepCount * fileSize;
        final payload = Uint8List(fileSize);
        final baseTime = DateTime.utc(2026, 1, 1, 0, 0, 0);

        // Write 500 files with reversed/shuffled modification times so sort
        // performs full O(N log N) comparisons.
        final files = <File>[];
        for (var i = 0; i < fileCount; i++) {
          final file = File(p.join(tempDir.path, 'img_$i.bin'));
          await file.writeAsBytes(payload);
          final orderIndex = (i * 197) % fileCount;
          await file.setLastModified(
            baseTime.add(Duration(seconds: orderIndex)),
          );
          files.add(file);
        }

        S1ImageCache.debugSetCacheDirectory(tempDir);
        S1ImageCache.setMaxCacheBytes(budgetBytes);

        // Measure max synchronous event-loop block time using a 1 ms periodic
        // timer while eviction runs.
        final tickWatch = Stopwatch()..start();
        var maxEventLoopGapUs = 0;
        final probe = Timer.periodic(const Duration(milliseconds: 1), (_) {
          final gapUs = tickWatch.elapsedMicroseconds;
          if (gapUs > maxEventLoopGapUs) {
            maxEventLoopGapUs = gapUs;
          }
          tickWatch.reset();
        });

        final totalWatch = Stopwatch()..start();
        try {
          await S1ImageCache.evictIfNeeded();
        } finally {
          totalWatch.stop();
          probe.cancel();
        }

        final remaining = await tempDir
            .list(recursive: true, followLinks: false)
            .where((e) => e is File)
            .length;
        final remainingBytes = await S1ImageCache.approximateSizeBytes();

        debugPrint(
          'S1ImageCache 500-file eviction benchmark: '
          'total=${(totalWatch.elapsedMicroseconds / 1000).toStringAsFixed(2)} ms, '
          'maxEventLoopGap=${(maxEventLoopGapUs / 1000).toStringAsFixed(2)} ms, '
          'remainingFiles=$remaining',
        );

        expect(remaining, keepCount);
        expect(remainingBytes, lessThanOrEqualTo(budgetBytes));
        // Keep a generous CI-safe upper bound while still catching multi-tens-of-ms
        // synchronous stat-in-sort regressions.
        expect(maxEventLoopGapUs, lessThan(25000));
      },
    );
  });
}
