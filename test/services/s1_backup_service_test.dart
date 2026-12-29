import 'package:drift/native.dart';
import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:s1er/models/blacklist_record.dart';
import 'package:s1er/models/reading_record.dart';
import 'package:s1er/services/app_database.dart';
import 'package:s1er/services/app_local_data.dart';
import 'package:s1er/services/backup/s1_backup_codec.dart';
import 'package:s1er/services/backup/s1_backup_service.dart';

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
