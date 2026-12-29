import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/providers/backup_provider.dart';
import 'package:s1er/providers/blacklist_provider.dart';
import 'package:s1er/providers/pinned_threads_provider.dart';
import 'package:s1er/providers/post_provider.dart';
import 'package:s1er/providers/reading_history_provider.dart';
import 'package:s1er/providers/settings_provider.dart';
import 'package:s1er/services/app_database.dart';
import 'package:s1er/services/app_local_data.dart';
import 'package:s1er/services/backup/s1_backup_codec.dart';

import '../helpers/test_theme.dart';

void main() {
  late AppDatabase db;
  late AppLocalData local;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    local = AppLocalData(db);
    await local.load();
  });

  tearDown(() async {
    await local.flushPendingWrites();
    await db.close();
  });

  testWidgets(
      'importS1Backup invalidates pollVotesBootstrapProvider and refreshes pollVoteCacheProvider',
      (tester) async {
    final payload = S1BackupPayload(
      manifest: {
        'format': s1BackupFormatId,
        'format_version': s1BackupFormatVersion,
        'exported_at': '2026-07-12T00:00:00Z',
        'contents': [
          'settings',
          'reading_history',
          'blacklist',
          'poll_votes',
          'pinned_threads',
        ],
      },
      settings: {
        'theme_mode': 'dark',
      },
      readingHistory: [
        {
          'uid': 'guest',
          'tid': '100',
          'subject': 'imported thread',
          'author': 'alice',
          'fid': '4',
          'last_read_page': 3,
          'last_read_floor': 85,
          'total_pages': 5,
          'total_replies': 120,
          'per_page': 30,
          'last_read_at': 2000,
          'first_read_at': 1000,
          'read_count': 2,
        },
      ],
      pollVotes: [
        {
          'uid': 'u1',
          'tid': '100',
          'option_ids': ['82381', '82382'],
        },
      ],
      blacklist: [
        {
          'uid': '55',
          'username': 'spammer',
          'created_at': 1710000000000,
          'reason': 'spam',
          'scope': ['thread', 'post'],
        },
      ],
      pinnedThreads: [
        {
          'tid': '999',
          'subject': 'pinned',
          'fid': '4',
          'pinnedAt': 1710000000000,
        },
      ],
    );
    final backupBytes = S1BackupCodec.encode(payload);

    late WidgetRef capturedRef;
    var pollBootstrapBuilds = 0;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localDataProvider.overrideWithValue(local),
          pollVotesBootstrapProvider.overrideWith((ref) async {
            pollBootstrapBuilds++;
            await ref.watch(localDataProvider).ensurePollVotesLoaded();
          }),
        ],
        child: wrapWithAppTheme(
          Consumer(
            builder: (context, ref, _) {
              capturedRef = ref;
              ref.watch(settingsProvider);
              ref.watch(readingHistoryProvider);
              ref.watch(pollVoteCacheProvider('u1'));
              ref.watch(blacklistProvider);
              ref.watch(pinnedThreadsProvider);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(pollBootstrapBuilds, 1);
    expect(
      capturedRef.read(pollVoteCacheProvider('u1')).getVotes('100'),
      isEmpty,
    );
    expect(capturedRef.read(settingsProvider).themeMode, 'system');
    expect(capturedRef.read(readingHistoryProvider).records, isEmpty);
    expect(capturedRef.read(blacklistProvider), isEmpty);
    expect(capturedRef.read(pinnedThreadsProvider), isEmpty);

    await tester.runAsync(() async {
      final result = await importS1Backup(
        capturedRef,
        pickBackupBytes: () async => backupBytes,
      );
      expect(result, isNotNull);
      expect(result!.pollVoteUpserts, 1);
      expect(result.readingHistoryUpserts, 1);
      expect(result.blacklistUpserts, 1);
    });
    await tester.pumpAndSettle();

    expect(pollBootstrapBuilds, 2);
    expect(
      capturedRef.read(pollVoteCacheProvider('u1')).getVotes('100'),
      ['82381', '82382'],
    );
    expect(capturedRef.read(settingsProvider).themeMode, 'dark');
    expect(
      capturedRef.read(readingHistoryProvider).byTid['100']?.lastReadFloor,
      85,
    );
    expect(capturedRef.read(blacklistProvider), hasLength(1));
    expect(capturedRef.read(blacklistProvider).single.username, 'spammer');
    expect(capturedRef.read(pinnedThreadsProvider), hasLength(1));
  });
}
