import 'dart:io';

import 'package:drift/drift.dart';
import 'package:yomu/src/data/logging/app_logger.dart';

/// SQLite `auto_vacuum = INCREMENTAL` 模式对应的 PRAGMA 枚举值。
const int kSqliteAutoVacuumIncremental = 2;

/// SQLite 跨连接/跨 Isolate 并发等待锁超时（毫秒）。
///
/// 双库拆分后冷启动期 `ProgressDatabase`（含升级与首次 `VACUUM`）与
/// `LocalCatalogDatabase`（`ATTACH` 旧库只读迁出）可能并发触碰同一文件；
/// 显式设置 10 秒 `busy_timeout` 避免 0ms 立即抛出 `SQLITE_BUSY`。
const int kSqliteBusyTimeoutMs = 10000;

/// 为当前数据库连接设置 `PRAGMA busy_timeout`，避免并发访问瞬时抛出 `SQLITE_BUSY`。
Future<void> configureSqliteBusyTimeout(
  DatabaseConnectionUser db, {
  int timeoutMs = kSqliteBusyTimeoutMs,
}) async {
  try {
    await db.customStatement('PRAGMA busy_timeout = $timeoutMs');
  } on Exception catch (error) {
    AppLogger.instance.warning(
      'SqliteMaintenance',
      'set busy_timeout skipped',
      error: error,
    );
  }
}

/// 开启 SQLite 增量空间回收（`PRAGMA auto_vacuum = INCREMENTAL`）。
///
/// - 新建空库或已有旧库（`auto_vacuum = 0`）均需在非事务状态下执行一次 `VACUUM`
///   才能将文件头永久切换为 `INCREMENTAL`（值为 2）；
/// - 后续只需零临时空间开销的 `PRAGMA incremental_vacuum` 即可实时把空闲页还给操作系统；
/// - 若设备极度缺空间导致首次 `VACUUM` 失败，仅记录日志并安全继续，绝不阻塞 App 启动。
Future<bool> configureIncrementalAutoVacuum(DatabaseConnectionUser db) async {
  try {
    final current = await _readSinglePragmaInt(db, 'PRAGMA auto_vacuum');
    if (current == kSqliteAutoVacuumIncremental) return true;

    await db.customStatement('PRAGMA auto_vacuum = INCREMENTAL');
    final pageCount = await _readSinglePragmaInt(db, 'PRAGMA page_count') ?? 0;
    if (pageCount > 0) {
      await db.customStatement('VACUUM');
    }
    final after = await _readSinglePragmaInt(db, 'PRAGMA auto_vacuum');
    return after == kSqliteAutoVacuumIncremental;
  } on Exception catch (error) {
    AppLogger.instance.warning(
      'SqliteMaintenance',
      'enable incremental auto_vacuum skipped',
      error: error,
    );
    return false;
  }
}

/// 将已标记为空闲页的磁盘空间即时还给操作系统（零额外临时磁盘需求）。
///
/// 返回本次回收的 SQLite 页数（每页通常为 4 KiB）；无空闲页或失败时返回 `0`。
Future<int> reclaimSqliteSpace(
  DatabaseConnectionUser db, {
  int? maxPages,
}) async {
  try {
    final mode = await _readSinglePragmaInt(db, 'PRAGMA auto_vacuum');
    if (mode != kSqliteAutoVacuumIncremental) return 0;

    final beforeFree =
        await _readSinglePragmaInt(db, 'PRAGMA freelist_count') ?? 0;
    if (beforeFree <= 0) return 0;

    if (maxPages != null && maxPages > 0) {
      await db.customStatement('PRAGMA incremental_vacuum($maxPages)');
    } else {
      await db.customStatement('PRAGMA incremental_vacuum');
    }

    final afterFree =
        await _readSinglePragmaInt(db, 'PRAGMA freelist_count') ?? 0;
    final reclaimed = beforeFree - afterFree;
    if (reclaimed > 0) {
      await _tryTruncateWal(db);
    }
    return reclaimed > 0 ? reclaimed : 0;
  } on Exception catch (error) {
    AppLogger.instance.warning(
      'SqliteMaintenance',
      'incremental_vacuum skipped',
      error: error,
    );
    return 0;
  }
}

/// 主动整理数据库空间（供设置页/存储管理页触发：回收空闲页并截断 WAL）。
///
/// 返回本次估计释放的字节数。
Future<int> compactSqliteDatabase(DatabaseConnectionUser db) async {
  try {
    final pageSize = await _readSinglePragmaInt(db, 'PRAGMA page_size') ?? 4096;
    final beforePages =
        await _readSinglePragmaInt(db, 'PRAGMA page_count') ?? 0;

    final isIncremental = await configureIncrementalAutoVacuum(db);
    if (isIncremental) {
      await reclaimSqliteSpace(db);
    } else {
      final freePages =
          await _readSinglePragmaInt(db, 'PRAGMA freelist_count') ?? 0;
      if (freePages > 0) {
        await db.customStatement('VACUUM');
      }
    }
    await _tryTruncateWal(db);

    final afterPages = await _readSinglePragmaInt(db, 'PRAGMA page_count') ?? 0;
    final savedPages = beforePages - afterPages;
    return savedPages > 0 ? savedPages * pageSize : 0;
  } on Exception catch (error) {
    AppLogger.instance.warning(
      'SqliteMaintenance',
      'compact skipped',
      error: error,
    );
    return 0;
  }
}

/// 统计 SQLite 主库及 `-wal` / `-shm` 伴生文件的真实磁盘占用字节数。
Future<int> sqliteFilesTotalBytes(File mainDbFile) async {
  var total = 0;
  for (final path in <String>[
    mainDbFile.path,
    '${mainDbFile.path}-wal',
    '${mainDbFile.path}-shm',
  ]) {
    try {
      final f = File(path);
      if (await f.exists()) {
        total += await f.length();
      }
    } on FileSystemException {
      // 忽略并发轮转中的伴生文件异常。
    }
  }
  return total;
}

Future<int?> _readSinglePragmaInt(
  DatabaseConnectionUser db,
  String pragmaSql,
) async {
  final rows = await db.customSelect(pragmaSql).get();
  if (rows.isEmpty) return null;
  final data = rows.first.data;
  if (data.isEmpty) return null;
  final value = data.values.first;
  if (value is int) return value;
  if (value is num) return value.toInt();
  return null;
}

Future<void> _tryTruncateWal(DatabaseConnectionUser db) async {
  try {
    final journalModeRows = await db.customSelect('PRAGMA journal_mode').get();
    final mode = journalModeRows.isEmpty
        ? ''
        : (journalModeRows.first.data.values.first?.toString().toLowerCase() ??
              '');
    if (mode == 'wal') {
      await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    }
  } on Exception catch (error) {
    // 非 WAL 模式或被短暂占用时安全忽略。
    AppLogger.instance.debug(
      'SqliteMaintenance',
      'wal checkpoint truncate skipped',
      error: error,
    );
  }
}
