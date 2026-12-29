import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:s1er/models/blacklist_record.dart';
import 'package:s1er/models/reading_record.dart';
import 'package:s1er/services/app_database.dart';
import 'package:s1er/services/app_local_data.dart';
import 'package:s1er/services/backup/bounded_inflate_stub.dart' as web_inflate;
import 'package:s1er/services/backup/bounded_inflate_types.dart';
import 'package:s1er/services/backup/s1_backup_codec.dart';
import 'package:s1er/services/backup/s1_backup_service.dart';

/// Patches the `uncompressedSize` field in both the local file header (+22)
/// and central directory header (+24) of every entry in [zipBytes].
Uint8List _patchZipUncompressedSize(Uint8List zipBytes, int fakeSize) {
  final patched = Uint8List.fromList(zipBytes);
  final data = ByteData.sublistView(patched);

  // Locate End of Central Directory (EOCD) signature 0x06054b50 from the end.
  var eocdOffset = -1;
  for (var i = patched.length - 22; i >= 0; i--) {
    if (data.getUint32(i, Endian.little) == 0x06054b50) {
      eocdOffset = i;
      break;
    }
  }
  if (eocdOffset < 0) {
    throw StateError('EOCD not found in ZIP');
  }

  final entryCount = data.getUint16(eocdOffset + 10, Endian.little);
  var cdOffset = data.getUint32(eocdOffset + 16, Endian.little);

  for (var i = 0; i < entryCount; i++) {
    if (data.getUint32(cdOffset, Endian.little) != 0x02014b50) {
      throw StateError('Invalid central directory signature at $cdOffset');
    }
    data.setUint32(cdOffset + 24, fakeSize, Endian.little);
    final fnLen = data.getUint16(cdOffset + 28, Endian.little);
    final exLen = data.getUint16(cdOffset + 30, Endian.little);
    final cmLen = data.getUint16(cdOffset + 32, Endian.little);
    final localOffset = data.getUint32(cdOffset + 42, Endian.little);

    if (data.getUint32(localOffset, Endian.little) != 0x04034b50) {
      throw StateError('Invalid local header signature at $localOffset');
    }
    data.setUint32(localOffset + 22, fakeSize, Endian.little);

    cdOffset += 46 + fnLen + exLen + cmLen;
  }

  return patched;
}

/// Patches the compression method field in both local (+8) and central (+10)
/// headers of every entry in [zipBytes].
Uint8List _patchZipCompressionMethod(Uint8List zipBytes, int method) {
  final patched = Uint8List.fromList(zipBytes);
  final data = ByteData.sublistView(patched);

  var eocdOffset = -1;
  for (var i = patched.length - 22; i >= 0; i--) {
    if (data.getUint32(i, Endian.little) == 0x06054b50) {
      eocdOffset = i;
      break;
    }
  }
  if (eocdOffset < 0) {
    throw StateError('EOCD not found in ZIP');
  }

  final entryCount = data.getUint16(eocdOffset + 10, Endian.little);
  var cdOffset = data.getUint32(eocdOffset + 16, Endian.little);

  for (var i = 0; i < entryCount; i++) {
    data.setUint16(cdOffset + 10, method, Endian.little);
    final fnLen = data.getUint16(cdOffset + 28, Endian.little);
    final exLen = data.getUint16(cdOffset + 30, Endian.little);
    final cmLen = data.getUint16(cdOffset + 32, Endian.little);
    final localOffset = data.getUint32(cdOffset + 42, Endian.little);
    data.setUint16(localOffset + 8, method, Endian.little);
    cdOffset += 46 + fnLen + exLen + cmLen;
  }

  return patched;
}

void main() {
  late AppDatabase db;
  late AppLocalData local;
  late S1BackupService service;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    local = AppLocalData(db);
    await local.load();
    service = S1BackupService(local);
  });

  tearDown(() async {
    await local.flushPendingWrites();
    await db.close();
  });

  PackageInfo info() => PackageInfo(
        appName: 'S1',
        packageName: 'com.example.s1',
        version: '1.0.0',
        buildNumber: '1',
      );

  group('S1BackupCodec', () {
    test('rejects wrong format', () {
      final wrong = S1BackupPayload(
        manifest: {
          'format': 'nope',
          'format_version': 1,
          'exported_at': '2026-07-12T00:00:00Z',
          'contents': <String>[],
        },
      );
      final bytes = S1BackupCodec.encode(wrong);
      expect(
        () => S1BackupCodec.decode(bytes),
        throwsA(isA<S1BackupException>()),
      );
    });

    test('rejects future format_version', () {
      final payload = S1BackupPayload(
        manifest: {
          'format': s1BackupFormatId,
          'format_version': s1BackupFormatVersion + 1,
          'exported_at': '2026-07-12T00:00:00Z',
          'contents': <String>[],
        },
      );
      final bytes = S1BackupCodec.encode(payload);
      expect(
        () => S1BackupCodec.decode(bytes),
        throwsA(isA<S1BackupException>()),
      );
    });

    test('rejects oversized compressed zip', () {
      final huge = Uint8List(S1BackupCodec.maxCompressedBytes + 1);
      expect(
        () => S1BackupCodec.decode(huge),
        throwsA(
          isA<S1BackupException>().having(
            (e) => e.message,
            'message',
            contains('过大'),
          ),
        ),
      );
    });

    test(
        'rejects single DEFLATE entry exceeding maxSingleFileBytes with spoofed header',
        () {
      const padBytes = 10 * 1024 * 1024;
      const manifestBody = '{"format":"s1-backup","format_version":1,'
          '"exported_at":"2026-07-12T00:00:00Z","contents":[]}';
      final uncompressedBytes = utf8.encode('${' ' * padBytes}$manifestBody');
      final archive = Archive()
        ..addFile(
          ArchiveFile(
            'manifest.json',
            uncompressedBytes.length,
            uncompressedBytes,
          ),
        );
      final normalZip = ZipEncoder().encodeBytes(archive);
      final spoofedZip = _patchZipUncompressedSize(normalZip, 64);

      expect(
        () => S1BackupCodec.decode(spoofedZip),
        throwsA(
          isA<S1BackupException>().having(
            (e) => e.message,
            'message',
            contains('备份内文件过大'),
          ),
        ),
      );
    });

    test(
        'rejects multiple DEFLATE entries exceeding maxUncompressedBytes with spoofed headers',
        () {
      const padBytes = 7 * 1024 * 1024;
      const manifestBody = '{"format":"s1-backup","format_version":1,'
          '"exported_at":"2026-07-12T00:00:00Z","contents":[]}';
      final paddedObject = utf8.encode('${' ' * padBytes}{}');
      final paddedArray = utf8.encode('${' ' * padBytes}[]');
      final manifestBytes = utf8.encode(manifestBody);

      final archive = Archive()
        ..addFile(
          ArchiveFile('manifest.json', manifestBytes.length, manifestBytes),
        )
        ..addFile(
          ArchiveFile('settings.json', paddedObject.length, paddedObject),
        )
        ..addFile(
          ArchiveFile('reading_history.json', paddedArray.length, paddedArray),
        )
        ..addFile(
          ArchiveFile('blacklist.json', paddedArray.length, paddedArray),
        )
        ..addFile(
          ArchiveFile('poll_votes.json', paddedArray.length, paddedArray),
        )
        ..addFile(
          ArchiveFile('pinned_threads.json', paddedArray.length, paddedArray),
        );
      final normalZip = ZipEncoder().encodeBytes(archive);
      final spoofedZip = _patchZipUncompressedSize(normalZip, 64);

      expect(
        () => S1BackupCodec.decode(spoofedZip),
        throwsA(
          isA<S1BackupException>().having(
            (e) => e.message,
            'message',
            contains('备份解压后过大'),
          ),
        ),
      );
    });

    test(
        'rejects unexpected DEFLATE entries exceeding maxUncompressedBytes with spoofed headers',
        () {
      const padBytes = 7 * 1024 * 1024;
      const manifestBody = '{"format":"s1-backup","format_version":1,'
          '"exported_at":"2026-07-12T00:00:00Z","contents":[]}';
      final manifestBytes = utf8.encode(manifestBody);
      final extraPayload = utf8.encode(' ' * padBytes);

      final archive = Archive()
        ..addFile(
          ArchiveFile('manifest.json', manifestBytes.length, manifestBytes),
        );
      for (var i = 0; i < 5; i++) {
        archive.addFile(
          ArchiveFile('extra_$i.txt', extraPayload.length, extraPayload),
        );
      }
      final normalZip = ZipEncoder().encodeBytes(archive);
      final spoofedZip = _patchZipUncompressedSize(normalZip, 64);

      expect(
        () => S1BackupCodec.decode(spoofedZip),
        throwsA(
          isA<S1BackupException>().having(
            (e) => e.message,
            'message',
            contains('备份解压后过大'),
          ),
        ),
      );
    });

    test(
        'rejects stored entry exceeding maxSingleFileBytes with spoofed header',
        () {
      const padBytes = 9 * 1024 * 1024;
      const manifestBody = '{"format":"s1-backup","format_version":1,'
          '"exported_at":"2026-07-12T00:00:00Z","contents":[]}';
      final uncompressedBytes = utf8.encode('${' ' * padBytes}$manifestBody');
      final archive = Archive()
        ..addFile(
          ArchiveFile.noCompress(
            'manifest.json',
            uncompressedBytes.length,
            uncompressedBytes,
          ),
        );
      final normalZip = ZipEncoder().encodeBytes(archive);
      final spoofedZip = _patchZipUncompressedSize(normalZip, 64);

      expect(
        () => S1BackupCodec.decode(spoofedZip),
        throwsA(
          isA<S1BackupException>().having(
            (e) => e.message,
            'message',
            contains('备份内文件过大'),
          ),
        ),
      );
    });

    test('rejects symlink entries in backup zip', () {
      const manifestBody = '{"format":"s1-backup","format_version":1,'
          '"exported_at":"2026-07-12T00:00:00Z","contents":[]}';
      final manifestBytes = utf8.encode(manifestBody);
      final targetBytes = utf8.encode('/etc/passwd');
      final archive = Archive()
        ..addFile(
          ArchiveFile('manifest.json', manifestBytes.length, manifestBytes),
        )
        ..addFile(ArchiveFile('link.json', targetBytes.length, targetBytes));
      final zipBytes = Uint8List.fromList(ZipEncoder().encodeBytes(archive));
      // Mark the second central directory entry as a UNIX symlink
      // (versionMadeBy high byte = 3, mode = 0120777 / 0xa1ff in upper 16 bits).
      final data = ByteData.sublistView(zipBytes);
      var eocdOffset = -1;
      for (var i = zipBytes.length - 22; i >= 0; i--) {
        if (data.getUint32(i, Endian.little) == 0x06054b50) {
          eocdOffset = i;
          break;
        }
      }
      var cdOffset = data.getUint32(eocdOffset + 16, Endian.little);
      // Skip first entry (manifest.json) to reach link.json.
      final firstFnLen = data.getUint16(cdOffset + 28, Endian.little);
      final firstExLen = data.getUint16(cdOffset + 30, Endian.little);
      final firstCmLen = data.getUint16(cdOffset + 32, Endian.little);
      cdOffset += 46 + firstFnLen + firstExLen + firstCmLen;
      data.setUint16(cdOffset + 4, 0x031e, Endian.little);
      data.setUint32(cdOffset + 38, 0xa1ff << 16, Endian.little);

      expect(
        () => S1BackupCodec.decode(zipBytes),
        throwsA(
          isA<S1BackupException>().having(
            (e) => e.message,
            'message',
            contains('符号链接'),
          ),
        ),
      );
    });

    test('rejects unsupported compression methods in backup zip', () {
      const manifestBody = '{"format":"s1-backup","format_version":1,'
          '"exported_at":"2026-07-12T00:00:00Z","contents":[]}';
      final manifestBytes = utf8.encode(manifestBody);
      final archive = Archive()
        ..addFile(
          ArchiveFile('manifest.json', manifestBytes.length, manifestBytes),
        );
      final zipBytes = ZipEncoder().encodeBytes(archive);
      final bzip2Zip = _patchZipCompressionMethod(zipBytes, 12);

      expect(
        () => S1BackupCodec.decode(bzip2Zip),
        throwsA(
          isA<S1BackupException>().having(
            (e) => e.message,
            'message',
            contains('压缩方式'),
          ),
        ),
      );
    });

    test('rejects duplicate entry names in backup zip', () {
      const manifestBody = '{"format":"s1-backup","format_version":1,'
          '"exported_at":"2026-07-12T00:00:00Z","contents":[]}';
      final manifestBytes = utf8.encode(manifestBody);
      // Archive deduplicates by filename on addFile, so add a same-length
      // placeholder name and rename it to manifest.json in the ZIP headers.
      final archive = Archive()
        ..addFile(
          ArchiveFile('manifest.json', manifestBytes.length, manifestBytes),
        )
        ..addFile(
          ArchiveFile('manifest.dup0', manifestBytes.length, manifestBytes),
        );
      final zipBytes = Uint8List.fromList(ZipEncoder().encodeBytes(archive));
      final data = ByteData.sublistView(zipBytes);
      var eocdOffset = -1;
      for (var i = zipBytes.length - 22; i >= 0; i--) {
        if (data.getUint32(i, Endian.little) == 0x06054b50) {
          eocdOffset = i;
          break;
        }
      }
      var cdOffset = data.getUint32(eocdOffset + 16, Endian.little);
      final firstFnLen = data.getUint16(cdOffset + 28, Endian.little);
      final firstExLen = data.getUint16(cdOffset + 30, Endian.little);
      final firstCmLen = data.getUint16(cdOffset + 32, Endian.little);
      cdOffset += 46 + firstFnLen + firstExLen + firstCmLen;
      final localOffset = data.getUint32(cdOffset + 42, Endian.little);
      final dupName = utf8.encode('manifest.json');
      zipBytes.setRange(cdOffset + 46, cdOffset + 46 + dupName.length, dupName);
      zipBytes.setRange(
        localOffset + 30,
        localOffset + 30 + dupName.length,
        dupName,
      );

      expect(
        () => S1BackupCodec.decode(zipBytes),
        throwsA(
          isA<S1BackupException>().having(
            (e) => e.message,
            'message',
            contains('重复文件'),
          ),
        ),
      );
    });

    test('ignores small unknown entries per backup format v1 spec', () {
      const manifestBody = '{"format":"s1-backup","format_version":1,'
          '"exported_at":"2026-07-12T00:00:00Z","contents":[]}';
      final manifestBytes = utf8.encode(manifestBody);
      final noteBytes = utf8.encode('hello world');
      final archive = Archive()
        ..addFile(
          ArchiveFile('manifest.json', manifestBytes.length, manifestBytes),
        )
        ..addFile(ArchiveFile('README.txt', noteBytes.length, noteBytes));
      final zipBytes = ZipEncoder().encodeBytes(archive);

      final decoded = S1BackupCodec.decode(zipBytes);
      expect(decoded.manifest['format'], s1BackupFormatId);
    });

    test('pure-Dart web fallback enforces single-file and total byte limits',
        () {
      final sample = Uint8List.fromList(utf8.encode('hello s1er backup' * 100));
      final compressed = Uint8List.fromList(Deflate(sample).getBytes());

      final ok = web_inflate.inflateRawDeflateBounded(
        compressed,
        maxSingleFileBytes: sample.length,
        remainingTotalBytes: sample.length,
      );
      expect(ok.bytes, equals(sample));
      expect(ok.inflatedLength, sample.length);

      expect(
        () => web_inflate.inflateRawDeflateBounded(
          compressed,
          maxSingleFileBytes: sample.length - 1,
          remainingTotalBytes: sample.length * 2,
        ),
        throwsA(
          isA<BoundedInflateLimitExceeded>().having(
            (e) => e.exceededTotal,
            'exceededTotal',
            isFalse,
          ),
        ),
      );

      expect(
        () => web_inflate.inflateRawDeflateBounded(
          compressed,
          maxSingleFileBytes: sample.length * 2,
          remainingTotalBytes: sample.length - 1,
        ),
        throwsA(
          isA<BoundedInflateLimitExceeded>().having(
            (e) => e.exceededTotal,
            'exceededTotal',
            isTrue,
          ),
        ),
      );
    });

    test('settings mapper excludes draft keys from export whitelist', () {
      final backup = S1BackupSettingsMapper.toBackup({
        'themeMode': 'dark',
        'compose_message_drafts': {'x': 1},
        'pm_message_drafts': {'y': 2},
        'new_thread_drafts': {'z': 3},
        'edit_post_drafts': {'w': 4},
        'whats_new_seen_version': '0.2.0',
        'update_ignored_version': '0.1.0',
      });
      expect(backup['theme_mode'], 'dark');
      expect(backup.containsKey('compose_message_drafts'), isFalse);
      expect(backup.containsKey('pm_message_drafts'), isFalse);
      expect(backup.containsKey('new_thread_drafts'), isFalse);
      expect(backup.containsKey('edit_post_drafts'), isFalse);
      expect(backup.containsKey('whats_new_seen_version'), isFalse);
      expect(backup.containsKey('update_ignored_version'), isFalse);
    });

    test('settings mapper round-trips snake_case', () {
      final backup = S1BackupSettingsMapper.toBackup({
        'themeMode': 'dark',
        'collapsedForums': {'4', '6'},
        'hiddenForums': {'75', '6'},
        'fontSize': 16,
        'imageLoadPolicy': 'wifiOnly',
        'avatarLoadPolicy': 'manual',
        'maxImagesPerPost': 20,
        'imageCacheLimitMb': 512,
        'shareImageFormat': 'webp',
        'sharePixelRatio': 2,
        'shareAdvancedExport': true,
        'shareShowLogo': false,
        'shareShowQr': false,
        'threadListDensity': 'compact',
        'postListDensity': 'standard',
        'compactListFullBleed': true,
        'threadListFiltersExpanded': false,
        'hideStickyThreads': true,
        'hideStickyForumOverrides': {'4', '9'},
      });
      expect(backup['theme_mode'], 'dark');
      expect(backup['collapsed_forums'], isA<List>());
      expect(backup['hidden_forums'], unorderedEquals(['75', '6']));
      expect(backup['font_size'], 16);
      expect(backup['image_load_policy'], 'wifi_only');
      expect(backup['avatar_load_policy'], 'manual');
      expect(backup['max_images_per_post'], 20);
      expect(backup['image_cache_limit_mb'], 512);
      expect(backup['share_image_format'], 'webp');
      expect(backup['share_pixel_ratio'], 2);
      expect(backup['share_advanced_export'], isTrue);
      expect(backup['share_show_logo'], isFalse);
      expect(backup['share_show_qr'], isFalse);
      expect(backup['thread_list_density'], 'compact');
      expect(backup['post_list_density'], 'standard');
      expect(backup['compact_list_full_bleed'], isTrue);
      expect(backup['thread_list_filters_expanded'], isFalse);
      expect(backup['hide_sticky_threads'], isTrue);
      expect(
        backup['hide_sticky_forum_overrides'],
        unorderedEquals(['4', '9']),
      );
      expect(backup.containsKey('use_dynamic_color'), isFalse);
      expect(backup.containsKey('simulate_dynamic'), isFalse);

      final app = S1BackupSettingsMapper.toApp({
        ...backup,
        'use_dynamic_color': true,
        'simulate_dynamic': true,
        'unknown_field': true,
      });
      expect(app['themeMode'], 'dark');
      expect(app['fontSize'], 16);
      expect(app['imageLoadPolicy'], 'wifiOnly');
      expect(app['avatarLoadPolicy'], 'manual');
      expect(app['maxImagesPerPost'], 20);
      expect(app['imageCacheLimitMb'], 512);
      expect(app['shareImageFormat'], 'webp');
      expect(app['sharePixelRatio'], 2);
      expect(app['shareAdvancedExport'], isTrue);
      expect(app['shareShowLogo'], isFalse);
      expect(app['shareShowQr'], isFalse);
      expect(app['compactListFullBleed'], isTrue);
      expect(app['hiddenForums'], ['75', '6']);
      expect(app['hideStickyThreads'], isTrue);
      expect(app['hideStickyForumOverrides'], ['4', '9']);
      expect(app.containsKey('useDynamicColor'), isFalse);
      expect(app.containsKey('simulateDynamic'), isFalse);
      expect(app.containsKey('unknown_field'), isFalse);
    });

    test('post signature settings map to snake_case', () {
      final backup = S1BackupSettingsMapper.toBackup({
        'postSignatureEnabled': false,
        'postSignatureShowDevice': false,
        'postSignatureCustom': '摸鱼',
      });
      expect(backup['post_signature_enabled'], isFalse);
      expect(backup['post_signature_show_device'], isFalse);
      expect(backup['post_signature_custom'], '摸鱼');

      final app = S1BackupSettingsMapper.toApp(backup);
      expect(app['postSignatureEnabled'], isFalse);
      expect(app['postSignatureShowDevice'], isFalse);
      expect(app['postSignatureCustom'], '摸鱼');
    });

    test('show_recent_history_on_home maps to camelCase', () {
      final backup = S1BackupSettingsMapper.toBackup({
        'showRecentHistoryOnHome': false,
      });
      expect(backup['show_recent_history_on_home'], isFalse);

      final app = S1BackupSettingsMapper.toApp(backup);
      expect(app['showRecentHistoryOnHome'], isFalse);
    });

    test('haptics_enabled maps to camelCase', () {
      final backup = S1BackupSettingsMapper.toBackup({
        'hapticsEnabled': false,
      });
      expect(backup['haptics_enabled'], isFalse);

      final app = S1BackupSettingsMapper.toApp(backup);
      expect(app['hapticsEnabled'], isFalse);
    });

    test('close_to_tray maps to camelCase', () {
      final backup = S1BackupSettingsMapper.toBackup({
        'closeToTray': true,
      });
      expect(backup['close_to_tray'], isTrue);

      final app = S1BackupSettingsMapper.toApp(backup);
      expect(app['closeToTray'], isTrue);
    });

    test('app_icon maps to camelCase', () {
      final backup = S1BackupSettingsMapper.toBackup({
        'appIcon': 'white',
      });
      expect(backup['app_icon'], 'white');

      final app = S1BackupSettingsMapper.toApp(backup);
      expect(app['appIcon'], 'white');
    });
  });

  group('S1BackupService L1 round-trip', () {
    test('exports and imports settings, history, votes, empty blacklist',
        () async {
      local.settings.put('themeMode', 'dark');
      local.settings.put('themeColor', 'green');
      local.settings.put('fontSize', 18);
      local.settings.put('collapsedForums', <String>['42']);

      local.putReadingRecord(
        'u1',
        ReadingRecord(
          tid: '100',
          subject: 'hello',
          author: 'alice',
          fid: '4',
          lastReadPage: 2,
          lastReadFloor: 45,
          totalPages: 10,
          totalReplies: 100,
          perPage: 40,
          lastReadAt: 1710000000000,
          firstReadAt: 1700000000000,
          readCount: 3,
        ),
      );
      local.putPollVotes('u1', '100', ['82381']);

      // Allow fire-and-forget writes to land before export reads memory
      // (export uses memory mirrors for history/votes).
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final exported = await service.exportL1(
        uid: 'u1',
        packageInfo: info(),
        platform: 'test',
      );
      expect(exported.fileName, contains('s1backup.zip'));
      expect(exported.payload.blacklist, isEmpty);
      expect(exported.payload.manifest['format'], s1BackupFormatId);

      // Wipe local and re-import
      await local.clearReadingRecords('u1');
      await local.clearPollVotes('u1');
      local.settings.put('themeMode', 'system');
      local.settings.put('themeColor', 'purple');
      local.settings.put('fontSize', 14);
      local.settings.put('collapsedForums', <String>[]);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final imported = await service.importL1(exported.bytes);
      expect(imported.settingsApplied, greaterThan(0));
      expect(imported.readingHistoryUpserts, 1);
      expect(imported.pollVoteUpserts, 1);
      expect(imported.blacklistUpserts, 0);

      expect(local.settings.get<String>('themeMode'), 'dark');
      expect(local.settings.get<String>('themeColor'), 'green');
      expect(local.settings.get<int>('fontSize'), 18);
      expect(local.readingHistory['u1_100']?['subject'], 'hello');
      expect(local.pollVotes['u1_100'], ['82381']);
      expect(exported.payload.settings?['use_dynamic_color'], equals(null));
      expect(exported.payload.settings?['simulate_dynamic'], equals(null));
    });

    test('import overwrites same reading history key', () async {
      local.putReadingRecord(
        'u1',
        ReadingRecord(
          tid: '100',
          subject: 'old',
          author: 'a',
          fid: '4',
          lastReadPage: 1,
          lastReadFloor: 1,
          totalPages: 1,
          totalReplies: 0,
          perPage: 40,
          lastReadAt: 1,
          firstReadAt: 1,
        ),
      );

      final payload = S1BackupPayload(
        manifest: {
          'format': s1BackupFormatId,
          'format_version': 1,
          'exported_at': '2026-07-12T00:00:00Z',
          'contents': ['reading_history'],
        },
        readingHistory: [
          {
            'uid': 'u1',
            'tid': '100',
            'subject': 'new',
            'author': 'b',
            'fid': '4',
            'last_read_page': 3,
            'last_read_floor': 9,
            'total_pages': 5,
            'total_replies': 20,
            'per_page': 40,
            'last_read_at': 99,
            'first_read_at': 1,
            'read_count': 2,
          },
        ],
      );

      await service.importPayload(payload);
      expect(local.readingHistory['u1_100']?['subject'], 'new');
      expect(local.readingHistory['u1_100']?['lastReadPage'], 3);
    });

    test(
        'importPayload cancels pending 400ms debounced write and preserves imported lastReadFloor',
        () async {
      local.putReadingRecord(
        'u1',
        ReadingRecord(
          tid: '100',
          subject: 'stale',
          author: 'a',
          fid: '4',
          lastReadPage: 1,
          lastReadFloor: 5,
          totalPages: 10,
          totalReplies: 300,
          perPage: 30,
          lastReadAt: 1000,
          firstReadAt: 1000,
        ),
      );

      final payload = S1BackupPayload(
        manifest: {
          'format': s1BackupFormatId,
          'format_version': 1,
          'exported_at': '2026-07-12T00:00:00Z',
          'contents': ['reading_history'],
        },
        readingHistory: [
          {
            'uid': 'u1',
            'tid': '100',
            'subject': 'imported',
            'author': 'b',
            'fid': '4',
            'last_read_page': 9,
            'last_read_floor': 250,
            'total_pages': 10,
            'total_replies': 300,
            'per_page': 30,
            'last_read_at': 2000,
            'first_read_at': 1000,
            'read_count': 4,
          },
        ],
      );

      await service.importPayload(payload);
      expect(local.readingHistory['u1_100']?['lastReadFloor'], 250);

      // Wait past the 400ms debounce window to ensure no stale timer overwrites.
      await Future<void>.delayed(const Duration(milliseconds: 500));

      expect(local.readingHistory['u1_100']?['lastReadFloor'], 250);
      final persisted = await (db.select(db.readingHistories)
            ..where((t) => t.uid.equals('u1') & t.tid.equals('100')))
          .getSingle();
      expect(persisted.lastReadFloor, 250);
      expect(persisted.subject, 'imported');
    });

    test('decode ignores missing optional files', () {
      final payload = S1BackupPayload(
        manifest: {
          'format': s1BackupFormatId,
          'format_version': 1,
          'exported_at': '2026-07-12T00:00:00Z',
          'contents': ['settings'],
        },
        settings: {'theme_mode': 'light'},
      );
      final bytes = S1BackupCodec.encode(payload);
      final decoded = S1BackupCodec.decode(Uint8List.fromList(bytes));
      expect(decoded.settings?['theme_mode'], 'light');
      expect(decoded.readingHistory, isEmpty);
      expect(decoded.blacklist, isEmpty);
    });

    test('exports and imports non-empty blacklist', () async {
      local.putBlacklistRecord(
        const BlacklistRecord(
          uid: '55',
          username: 'blocked',
          createdAt: 1710000000000,
          reason: 'spam',
          scope: ['thread', 'post', 'pm'],
        ),
      );
      await local.flushPendingWrites();

      final exported = await service.exportL1(
        uid: 'u1',
        packageInfo: info(),
        platform: 'test',
      );
      expect(exported.payload.blacklist, hasLength(1));
      expect(exported.payload.blacklist.first['uid'], '55');
      expect(
        exported.payload.blacklist.first['scope'],
        ['thread', 'post', 'pm'],
      );

      await local.clearBlacklist();
      await local.flushPendingWrites();
      expect(local.blacklist, isEmpty);

      final imported = await service.importL1(exported.bytes);
      expect(imported.blacklistUpserts, 1);
      expect(local.blacklist['55']?.username, 'blocked');
      expect(local.blacklist['55']?.reason, 'spam');
      expect(local.blacklist['55']?.scope, ['thread', 'post', 'pm']);
    });

    test('export rejects corrupted blacklist scope json', () async {
      await db.into(db.blacklistEntries).insert(
            BlacklistEntriesCompanion.insert(
              uid: 'u1',
              username: const Value('alice'),
              createdAt: 1,
              reason: const Value('bad data'),
              scopeJson: const Value('{oops'),
            ),
          );

      await expectLater(
        service.exportL1(
          uid: 'u1',
          packageInfo: info(),
          platform: 'test',
        ),
        throwsA(isA<S1BackupException>()),
      );
    });
  });
}
