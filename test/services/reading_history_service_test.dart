import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s1er/models/reading_record.dart';
import 'package:s1er/services/app_database.dart';
import 'package:s1er/services/app_local_data.dart';
import 'package:s1er/services/reading_history_service.dart';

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

  ReadingHistoryService service(String uid) =>
      ReadingHistoryService(local, uid);

  void record(
    ReadingHistoryService s,
    String tid, {
    int page = 1,
    int totalPages = 3,
    bool isNewVisit = true,
  }) {
    s.updateProgress(
      tid: tid,
      page: page,
      floorInPage: 5,
      subject: '主题$tid',
      author: 'a',
      fid: '4',
      totalPages: totalPages,
      totalReplies: 100,
      perPage: 40,
      isNewVisit: isNewVisit,
    );
  }

  test('创建记录并计算绝对楼层', () {
    final s = service('u1');
    record(s, '100', page: 2);
    final r = s.getRecord('100');
    expect(r, isNotNull);
    expect(r!.lastReadPage, 2);
    expect(r.lastReadFloor, 45);
    expect(r.readCount, 1);
  });

  test('回到更早页写回时不压低 lastReadFloor', () {
    final s = service('u1');
    s.updateProgress(
      tid: '100',
      page: 4,
      floorInPage: 10,
      subject: '主题',
      author: 'a',
      fid: '4',
      totalPages: 10,
      totalReplies: 300,
      perPage: 30,
      isNewVisit: true,
    );
    expect(s.getRecord('100')!.lastReadFloor, 100);

    s.updateProgress(
      tid: '100',
      page: 1,
      floorInPage: 1,
      subject: '主题',
      author: 'a',
      fid: '4',
      totalPages: 10,
      totalReplies: 300,
      perPage: 30,
      isNewVisit: false,
    );
    final r = s.getRecord('100')!;
    expect(r.lastReadFloor, 100);
    expect(r.lastReadPage, 4);
  });

  test('前进写回时仍抬高 lastReadFloor', () {
    final s = service('u1');
    s.updateProgress(
      tid: '100',
      page: 1,
      floorInPage: 5,
      subject: '主题',
      author: 'a',
      fid: '4',
      totalPages: 5,
      totalReplies: 100,
      perPage: 30,
      isNewVisit: true,
    );
    s.updateProgress(
      tid: '100',
      page: 2,
      floorInPage: 3,
      subject: '主题',
      author: 'a',
      fid: '4',
      totalPages: 5,
      totalReplies: 100,
      perPage: 30,
      isNewVisit: false,
    );
    final r = s.getRecord('100')!;
    expect(r.lastReadFloor, 33);
    expect(r.lastReadPage, 2);
  });

  test('readCount 仅在 isNewVisit 时递增（翻页不计）', () {
    final s = service('u1');
    record(s, '100', page: 1, isNewVisit: true);
    record(s, '100', page: 2, isNewVisit: false);
    expect(s.getRecord('100')!.readCount, 1);
    record(s, '100', page: 1, isNewVisit: true);
    expect(s.getRecord('100')!.readCount, 2);
  });

  test('firstReadAt 在更新时保持不变', () {
    final s = service('u1');
    record(s, '100');
    final first = s.getRecord('100')!.firstReadAt;
    record(s, '100', page: 2, isNewVisit: false);
    expect(s.getRecord('100')!.firstReadAt, first);
  });

  test('getAllRecords 按 lastReadAt 倒序', () async {
    final s = service('u1');
    record(s, 'A');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    record(s, 'B');
    final all = s.getAllRecords();
    expect(all.map((e) => e.tid).toList(), ['B', 'A']);
  });

  test('多账号隔离：仅返回/清空当前 uid 的记录', () async {
    final u1 = service('u1');
    final guest = service('guest');
    record(u1, '100');
    record(guest, '200');

    expect(u1.getAllRecords().map((e) => e.tid), ['100']);
    expect(guest.getAllRecords().map((e) => e.tid), ['200']);
    expect(u1.count, 1);

    await u1.clearAll();
    expect(u1.getAllRecords(), isEmpty);
    expect(guest.getRecord('200'), isNotNull);
  });

  test('deleteRecord 只删当前用户对应 tid', () {
    final s = service('u1');
    record(s, '100');
    record(s, '101');
    s.deleteRecord('100');
    expect(s.getRecord('100'), isNull);
    expect(s.getRecord('101'), isNotNull);
  });

  test('超过上限按 lastReadAt 淘汰最旧（按 uid 计数）', () async {
    final s = service('u1');
    for (var i = 0; i < ReadingHistoryService.maxRecords + 2; i++) {
      record(s, 't$i');
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(s.count, ReadingHistoryService.maxRecords);
    expect(s.getRecord('t0'), isNull);
    expect(s.getRecord('t1'), isNull);
    expect(s.getRecord('t2'), isNotNull);
  });

  test('migrateGuestRecords moves guest keys to uid prefix', () {
    final guest = service('guest');
    record(guest, '42');
    expect(guest.getRecord('42'), isNotNull);

    final user = ReadingHistoryService(local, '10001');
    user.migrateGuestRecords('10001');

    expect(guest.getRecord('42'), isNull);
    expect(user.getRecord('42'), isNotNull);
  });

  test(
      'migrateGuestRecords merges overlapping records without lowering progress',
      () {
    local.putReadingRecord(
      '10001',
      ReadingRecord(
        tid: '42',
        subject: 'old title',
        author: 'alice',
        fid: '4',
        lastReadPage: 6,
        lastReadFloor: 180,
        totalPages: 10,
        totalReplies: 280,
        perPage: 30,
        lastReadAt: 2000,
        firstReadAt: 1500,
        readCount: 4,
      ),
    );
    local.putReadingRecord(
      'guest',
      ReadingRecord(
        tid: '42',
        subject: 'new title',
        author: 'alice',
        fid: '4',
        lastReadPage: 1,
        lastReadFloor: 12,
        totalPages: 12,
        totalReplies: 320,
        perPage: 30,
        lastReadAt: 3000,
        firstReadAt: 1000,
        readCount: 2,
      ),
    );

    final user = ReadingHistoryService(local, '10001');
    user.migrateGuestRecords('10001');

    expect(service('guest').getRecord('42'), isNull);
    final merged = user.getRecord('42');
    expect(merged, isNotNull);
    expect(merged!.lastReadFloor, 180);
    expect(merged.lastReadPage, pageForFloor(180, perPage: 30));
    expect(merged.lastReadAt, 3000);
    expect(merged.firstReadAt, 1000);
    expect(merged.readCount, 6);
    expect(merged.subject, 'new title');
    expect(merged.totalPages, 12);
    expect(merged.totalReplies, 320);
  });

  test(
      'migrateGuestRecords keeps higher guest floor and earliest non-zero firstReadAt',
      () {
    local.putReadingRecord(
      '10001',
      ReadingRecord(
        tid: '77',
        subject: 'account title',
        author: 'bob',
        fid: '6',
        lastReadPage: 1,
        lastReadFloor: 15,
        totalPages: 5,
        totalReplies: 120,
        perPage: 40,
        lastReadAt: 5000,
        firstReadAt: 0,
        readCount: 3,
      ),
    );
    local.putReadingRecord(
      'guest',
      ReadingRecord(
        tid: '77',
        subject: 'guest title',
        author: 'bob',
        fid: '6',
        lastReadPage: 3,
        lastReadFloor: 95,
        totalPages: 5,
        totalReplies: 120,
        perPage: 40,
        lastReadAt: 4000,
        firstReadAt: 1200,
        readCount: 1,
      ),
    );

    final user = ReadingHistoryService(local, '10001');
    user.migrateGuestRecords('10001');

    final merged = user.getRecord('77');
    expect(merged, isNotNull);
    expect(merged!.lastReadFloor, 95);
    expect(merged.lastReadPage, pageForFloor(95, perPage: 40));
    expect(merged.lastReadAt, 5000);
    expect(merged.firstReadAt, 1200);
    expect(merged.readCount, 4);
  });

  test('migrateGuestRecords evicts oldest records to stay within maxRecords',
      () {
    for (var i = 0; i < ReadingHistoryService.maxRecords; i++) {
      local.putReadingRecord(
        '10001',
        ReadingRecord(
          tid: 'u$i',
          subject: 'user $i',
          author: 'a',
          fid: '4',
          lastReadPage: 1,
          lastReadFloor: 1,
          totalPages: 1,
          totalReplies: 0,
          perPage: 30,
          lastReadAt: 1000 + i,
          firstReadAt: 1000 + i,
          readCount: 1,
        ),
      );
    }
    for (var i = 0; i < 3; i++) {
      local.putReadingRecord(
        'guest',
        ReadingRecord(
          tid: 'g$i',
          subject: 'guest $i',
          author: 'a',
          fid: '4',
          lastReadPage: 1,
          lastReadFloor: 10,
          totalPages: 1,
          totalReplies: 0,
          perPage: 30,
          lastReadAt: 10000 + i,
          firstReadAt: 10000 + i,
          readCount: 1,
        ),
      );
    }

    final user = ReadingHistoryService(local, '10001');
    user.migrateGuestRecords('10001');

    expect(user.count, ReadingHistoryService.maxRecords);
    expect(user.getRecord('u0'), isNull);
    expect(user.getRecord('u1'), isNull);
    expect(user.getRecord('u2'), isNull);
    expect(user.getRecord('u3'), isNotNull);
    expect(user.getRecord('g0'), isNotNull);
    expect(user.getRecord('g1'), isNotNull);
    expect(user.getRecord('g2'), isNotNull);
  });
}
