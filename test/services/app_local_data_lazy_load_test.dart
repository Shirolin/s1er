import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/services/app_database.dart';
import 'package:s1er/services/app_local_data.dart';

class _FailOnceSelectInterceptor extends QueryInterceptor {
  _FailOnceSelectInterceptor(this.tableName);

  final String tableName;
  int attempts = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (statement.contains(tableName)) {
      attempts++;
      if (attempts == 1) {
        throw StateError('transient read failure on $tableName');
      }
    }
    return super.runSelect(executor, statement, args);
  }
}

void main() {
  group('AppLocalData lazy load', () {
    late AppDatabase db;
    late AppLocalData local;

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      db = AppDatabase.forTesting(NativeDatabase.memory());
      local = AppLocalData(db);
    });

    tearDown(() async {
      await db.close();
    });

    Future<void> seedReadingHistory() async {
      await db.into(db.readingHistories).insert(
            ReadingHistoriesCompanion.insert(
              uid: 'u1',
              tid: '100',
              subject: const Value('subject'),
              author: const Value('alice'),
              fid: const Value('4'),
              lastReadPage: const Value(2),
              lastReadFloor: const Value(45),
              totalPages: const Value(10),
              totalReplies: const Value(100),
              perPage: const Value(40),
              lastReadAt: 1710000000000,
              firstReadAt: 1700000000000,
              readCount: const Value(3),
            ),
          );
    }

    Future<void> seedPollVotes() async {
      await db.into(db.pollVotes).insert(
            PollVotesCompanion.insert(
              uid: 'u1',
              tid: '100',
              optionIdsJson: '["82381"]',
            ),
          );
    }

    test('loadEssentials does not load lazy tables', () async {
      await seedReadingHistory();
      await seedPollVotes();

      await local.loadEssentials();

      expect(local.readingHistory, isEmpty);
      expect(local.pollVotes, isEmpty);
    });

    test('ensureReadingHistoryLoaded is idempotent', () async {
      await seedReadingHistory();
      await local.loadEssentials();

      await local.ensureReadingHistoryLoaded();
      expect(local.readingHistory['u1_100']?['subject'], 'subject');

      local.readingHistory['u1_100']!['subject'] = 'mutated';
      await local.ensureReadingHistoryLoaded();
      expect(local.readingHistory['u1_100']?['subject'], 'mutated');
    });

    test('ensurePollVotesLoaded loads poll votes', () async {
      await seedPollVotes();
      await local.loadEssentials();

      await local.ensurePollVotesLoaded();

      expect(local.pollVotes['u1_100'], ['82381']);
    });

    test('ensureAllLoaded loads both lazy tables', () async {
      await seedReadingHistory();
      await seedPollVotes();
      await local.loadEssentials();

      await local.ensureAllLoaded();

      expect(local.readingHistory['u1_100']?['tid'], '100');
      expect(local.pollVotes['u1_100'], ['82381']);
    });

    test('load helper loads essentials and all tables', () async {
      await seedReadingHistory();
      await seedPollVotes();

      await local.load();

      expect(local.readingHistory['u1_100']?['tid'], '100');
      expect(local.pollVotes['u1_100'], ['82381']);
    });
  });

  group('AppLocalData lazy load retry after transient error', () {
    setUp(TestWidgetsFlutterBinding.ensureInitialized);

    test('ensureReadingHistoryLoaded clears cached future on error and retries',
        () async {
      final interceptor = _FailOnceSelectInterceptor('reading_histories');
      final flakyDb = AppDatabase.forTesting(
        NativeDatabase.memory().interceptWith(interceptor),
      );
      addTearDown(flakyDb.close);
      final flakyLocal = AppLocalData(flakyDb);

      await flakyDb.into(flakyDb.readingHistories).insert(
            ReadingHistoriesCompanion.insert(
              uid: 'u1',
              tid: '100',
              subject: const Value('recovered'),
              author: const Value('alice'),
              fid: const Value('4'),
              lastReadPage: const Value(2),
              lastReadFloor: const Value(45),
              totalPages: const Value(10),
              totalReplies: const Value(100),
              perPage: const Value(40),
              lastReadAt: 1710000000000,
              firstReadAt: 1700000000000,
              readCount: const Value(3),
            ),
          );

      await expectLater(
        flakyLocal.ensureReadingHistoryLoaded(),
        throwsStateError,
      );
      expect(interceptor.attempts, 1);

      await flakyLocal.ensureReadingHistoryLoaded();
      expect(interceptor.attempts, 2);
      expect(flakyLocal.readingHistory['u1_100']?['subject'], 'recovered');

      // Subsequent call is cached after success.
      await flakyLocal.ensureReadingHistoryLoaded();
      expect(interceptor.attempts, 2);
    });

    test('ensurePollVotesLoaded clears cached future on error and retries',
        () async {
      final interceptor = _FailOnceSelectInterceptor('poll_votes');
      final flakyDb = AppDatabase.forTesting(
        NativeDatabase.memory().interceptWith(interceptor),
      );
      addTearDown(flakyDb.close);
      final flakyLocal = AppLocalData(flakyDb);

      await flakyDb.into(flakyDb.pollVotes).insert(
            PollVotesCompanion.insert(
              uid: 'u1',
              tid: '100',
              optionIdsJson: '["82381"]',
            ),
          );

      await expectLater(
        flakyLocal.ensurePollVotesLoaded(),
        throwsStateError,
      );
      expect(interceptor.attempts, 1);

      await flakyLocal.ensurePollVotesLoaded();
      expect(interceptor.attempts, 2);
      expect(flakyLocal.pollVotes['u1_100'], ['82381']);

      await flakyLocal.ensurePollVotesLoaded();
      expect(interceptor.attempts, 2);
    });

    test('ensureBlacklistLoaded clears cached future on error and retries',
        () async {
      final interceptor = _FailOnceSelectInterceptor('blacklist_entries');
      final flakyDb = AppDatabase.forTesting(
        NativeDatabase.memory().interceptWith(interceptor),
      );
      addTearDown(flakyDb.close);
      final flakyLocal = AppLocalData(flakyDb);

      await flakyDb.into(flakyDb.blacklistEntries).insert(
            BlacklistEntriesCompanion.insert(
              uid: '55',
              username: const Value('blocked'),
              createdAt: 1710000000000,
              reason: const Value('spam'),
              scopeJson: const Value('["thread","post"]'),
            ),
          );

      await expectLater(
        flakyLocal.ensureBlacklistLoaded(),
        throwsStateError,
      );
      expect(interceptor.attempts, 1);

      await flakyLocal.ensureBlacklistLoaded();
      expect(interceptor.attempts, 2);
      expect(flakyLocal.blacklist['55']?.username, 'blocked');

      await flakyLocal.ensureBlacklistLoaded();
      expect(interceptor.attempts, 2);
    });
  });
}
