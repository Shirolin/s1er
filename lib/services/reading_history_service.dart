import '../models/reading_record.dart';
import 'app_local_data.dart';

/// 阅读历史服务层：封装本地 CRUD 与按用户隔离的 LRU 淘汰。
///
/// - 接收已在 `main.dart` 初始化的 [AppLocalData]，不自行 open（遵守架构边界）。
/// - key 格式 `{uid}_{tid}`，实现多账号隔离；uid 为空时调用方应传 `guest`。
class ReadingHistoryService {
  ReadingHistoryService(this._local, this._uid);

  final AppLocalData _local;
  final String _uid;

  static const int maxRecords = 500;

  String _key(String tid) => '${_uid}_$tid';

  bool _belongsToUser(String key) => key.startsWith('${_uid}_');

  void updateProgress({
    required String tid,
    required int page,
    required int floorInPage,
    required String subject,
    required String author,
    required String fid,
    required int totalPages,
    required int totalReplies,
    required int perPage,
    bool isNewVisit = false,
  }) {
    if (tid.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final ppp = perPage > 0 ? perPage : 1;
    final computedFloor = (page - 1) * ppp + floorInPage;
    final key = _key(tid);
    final existing = _local.readingHistory[key];
    final firstReadAt = existing != null
        ? ((existing['firstReadAt'] as num?)?.toInt() ?? now)
        : now;
    final prevCount =
        existing != null ? ((existing['readCount'] as num?)?.toInt() ?? 0) : 0;
    final existingFloor = existing != null
        ? ((existing['lastReadFloor'] as num?)?.toInt() ?? 0)
        : 0;
    // 进度只增不减：回到更早页写回时不得压低续读楼层。
    final absoluteFloor =
        computedFloor > existingFloor ? computedFloor : existingFloor;
    final lastReadPage = pageForFloor(absoluteFloor, perPage: ppp);

    final record = ReadingRecord(
      tid: tid,
      subject: subject,
      author: author,
      fid: fid,
      lastReadPage: lastReadPage,
      lastReadFloor: absoluteFloor,
      totalPages: totalPages,
      totalReplies: totalReplies,
      perPage: perPage,
      lastReadAt: now,
      firstReadAt: firstReadAt,
      readCount: isNewVisit ? prevCount + 1 : (prevCount == 0 ? 1 : prevCount),
    );
    _local.putReadingRecord(_uid, record);
    _evictIfNeeded();
  }

  ReadingRecord? getRecord(String tid) {
    final data = _local.readingHistory[_key(tid)];
    if (data == null) return null;
    return ReadingRecord.fromJson(Map<String, dynamic>.from(data));
  }

  List<ReadingRecord> getAllRecords() {
    final records = <ReadingRecord>[];
    for (final entry in _local.readingHistory.entries) {
      if (!_belongsToUser(entry.key)) continue;
      records
          .add(ReadingRecord.fromJson(Map<String, dynamic>.from(entry.value)));
    }
    records.sort((a, b) => b.lastReadAt.compareTo(a.lastReadAt));
    return records;
  }

  int get count => _local.readingHistory.keys.where(_belongsToUser).length;

  void deleteRecord(String tid) {
    _local.deleteReadingRecord(_uid, tid);
  }

  Future<void> clearAll() => _local.clearReadingRecords(_uid);

  void migrateGuestRecords(String uid) {
    if (uid.isEmpty || uid == 'guest') return;
    const guestPrefix = 'guest_';
    final toMigrate = <String, Map<String, dynamic>>{};
    for (final entry in _local.readingHistory.entries) {
      if (!entry.key.startsWith(guestPrefix)) continue;
      final tid = entry.key.substring(guestPrefix.length);
      toMigrate[tid] = Map<String, dynamic>.from(entry.value);
    }
    if (toMigrate.isEmpty) return;
    for (final entry in toMigrate.entries) {
      final tid = entry.key;
      final guest = ReadingRecord.fromJson(entry.value);
      final existingRaw = _local.readingHistory['${uid}_$tid'];
      final ReadingRecord merged;
      if (existingRaw == null) {
        merged = ReadingRecord(
          tid: tid,
          subject: guest.subject,
          author: guest.author,
          fid: guest.fid,
          lastReadPage: guest.lastReadPage,
          lastReadFloor: guest.lastReadFloor,
          totalPages: guest.totalPages,
          totalReplies: guest.totalReplies,
          perPage: guest.perPage,
          lastReadAt: guest.lastReadAt,
          firstReadAt: guest.firstReadAt,
          readCount: guest.readCount,
        );
      } else {
        final existing =
            ReadingRecord.fromJson(Map<String, dynamic>.from(existingRaw));
        final newer =
            guest.lastReadAt >= existing.lastReadAt ? guest : existing;
        final older = identical(newer, guest) ? existing : guest;
        final mergedFloor = guest.lastReadFloor > existing.lastReadFloor
            ? guest.lastReadFloor
            : existing.lastReadFloor;
        final mergedPerPage = newer.perPage > 0 ? newer.perPage : older.perPage;
        final effectivePpp =
            mergedPerPage > 0 ? mergedPerPage : existing.effectivePerPage;
        final mergedLastReadAt = guest.lastReadAt > existing.lastReadAt
            ? guest.lastReadAt
            : existing.lastReadAt;
        final mergedFirstReadAt =
            _earliestNonZero(existing.firstReadAt, guest.firstReadAt);
        merged = ReadingRecord(
          tid: tid,
          subject: newer.subject.isNotEmpty ? newer.subject : older.subject,
          author: newer.author.isNotEmpty ? newer.author : older.author,
          fid: newer.fid.isNotEmpty ? newer.fid : older.fid,
          lastReadPage: pageForFloor(mergedFloor, perPage: effectivePpp),
          lastReadFloor: mergedFloor,
          totalPages: guest.totalPages > existing.totalPages
              ? guest.totalPages
              : existing.totalPages,
          totalReplies: guest.totalReplies > existing.totalReplies
              ? guest.totalReplies
              : existing.totalReplies,
          perPage: mergedPerPage,
          lastReadAt: mergedLastReadAt,
          firstReadAt: mergedFirstReadAt,
          readCount: existing.readCount + guest.readCount,
        );
      }
      _local.putReadingRecord(uid, merged);
      _local.deleteReadingRecord('guest', tid);
    }
    _evictIfNeeded(uid);
  }

  static int _earliestNonZero(int a, int b) {
    if (a <= 0) return b > 0 ? b : 0;
    if (b <= 0) return a;
    return a < b ? a : b;
  }

  void _evictIfNeeded([String? targetUid]) {
    final ownerUid = targetUid ?? _uid;
    final prefix = '${ownerUid}_';
    final keys = _local.readingHistory.keys
        .where((key) => key.startsWith(prefix))
        .toList();
    if (keys.length <= maxRecords) return;
    keys.sort((a, b) {
      final at =
          (_local.readingHistory[a]?['lastReadAt'] as num?)?.toInt() ?? 0;
      final bt =
          (_local.readingHistory[b]?['lastReadAt'] as num?)?.toInt() ?? 0;
      return at.compareTo(bt);
    });
    final removeCount = keys.length - maxRecords;
    for (final key in keys.take(removeCount)) {
      final tid = key.substring(prefix.length);
      _local.deleteReadingRecord(ownerUid, tid);
    }
  }
}
