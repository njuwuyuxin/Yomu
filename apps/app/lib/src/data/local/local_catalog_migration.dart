import 'dart:io';

import 'package:drift/drift.dart';
import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';

/// 标记旧版 `komga_native.sqlite`（v4–v8）编目表已完成迁出的元信息键名。
const String kLegacyProgressMigratedMetaKey = 'legacy_progress_migrated';

const List<String> _migratedTables = <String>[
  'local_series_rows',
  'local_books_rows',
  'local_pages_rows',
  'local_book_chapters_rows',
  'local_mounted_roots_rows',
  'local_collections_rows',
  'local_read_lists_rows',
];

const List<String> _coreCatalogTables = <String>[
  'local_series_rows',
  'local_books_rows',
  'local_mounted_roots_rows',
  'local_collections_rows',
  'local_read_lists_rows',
];

const List<Duration> _defaultBusyRetryDelays = <Duration>[
  Duration(milliseconds: 100),
  Duration(milliseconds: 300),
  Duration(milliseconds: 800),
];

/// 执行 [LocalCatalogDatabase] 的 schema 升级。
Future<void> runLocalCatalogUpgrade(
  LocalCatalogDatabase db,
  Migrator m, {
  required int from,
}) async {
  if (from < 2) {
    await m.createTable(db.localCatalogMetaRows);
    // v1 升级到 v2：若核心编目表已有数据，说明历史迁移已成功落盘，立即写入完成标记，
    // 防止用户后续删光本地漫画时旧库记录复活；若 v1 仍为空库，则保留未落标状态以便本次启动自动补迁。
    if (!await isLocalCatalogEmpty(db)) {
      await markLegacyCatalogMigrationCompleted(db);
    }
  }
}

/// 判断编目库核心业务表是否全部为空。
Future<bool> isLocalCatalogEmpty(LocalCatalogDatabase db) async {
  for (final table in _coreCatalogTables) {
    final rows = await db.customSelect('SELECT 1 FROM "$table" LIMIT 1').get();
    if (rows.isNotEmpty) return false;
  }
  return true;
}

/// 持久化写入“旧版合并库编目迁移已完成”标记。
Future<void> markLegacyCatalogMigrationCompleted(LocalCatalogDatabase db) {
  return db
      .into(db.localCatalogMetaRows)
      .insertOnConflictUpdate(
        const LocalCatalogMetaRowsCompanion(
          key: Value<String>(kLegacyProgressMigratedMetaKey),
          value: Value<String>('1'),
        ),
      );
}

/// 将旧版 `komga_native.sqlite`（v4–v8）中的 7 张 `local_*` 表无损原子迁入 [db]。
///
/// 安全保证：
/// - 持久化完成标记（`local_catalog_meta_rows`）：仅在旧库文件实际存在且已初始化、
///   并经 `ATTACH` 完成检查/拷贝的同一 SQLite 事务内原子落标；路径暂不可用或旧库尚未懒创建时
///   在旧库未就绪前不写完成标记，避免误跳过迁移导致书目 ID 变化、进度与书签失联；
/// - 显式等待 `ProgressDatabase` 完成升级与 `VACUUM`（`waitForLegacyDbReady`），
///   配合 `PRAGMA busy_timeout` 与 `SQLITE_BUSY` 退避重试，避免并发打开撞锁导致静默跳过；
/// - 若本次迁移因锁争用或临时异常失败则不落标，下次冷启动仍可用 `INSERT OR IGNORE` 无损补迁且不覆盖用户新建数据。
Future<void> migrateLegacyCatalogIfNeeded(
  LocalCatalogDatabase db, {
  List<Duration> retryDelays = _defaultBusyRetryDelays,
}) async {
  final resolver = db.legacyProgressDbPath;
  if (resolver == null) return;
  try {
    if (await _isMigrationCompleted(db)) return;

    final path = await resolver();
    if (path == null || path.isEmpty || !File(path).existsSync()) {
      return;
    }

    final waitReady = db.waitForLegacyDbReady;
    if (waitReady != null) {
      try {
        await waitReady();
      } on Exception catch (error) {
        AppLogger.instance.warning(
          'LocalCatalogDatabase',
          'waitForLegacyDbReady skipped',
          error: error,
        );
      }
    }

    final maxAttempts = retryDelays.length + 1;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        await _attachAndCopyAtomically(db, path);
        return;
      } on Exception catch (error) {
        final isLast = attempt == maxAttempts - 1;
        if (isLast || !_isTransientBusyError(error)) rethrow;
        await Future<void>.delayed(retryDelays[attempt]);
      }
    }
  } on Exception catch (error) {
    // 迁移失败时不落完成标记、不阻塞编目库打开，下次冷启动仍可幂等补迁。
    AppLogger.instance.warning(
      'LocalCatalogDatabase',
      'legacy catalog migration deferred',
      error: error,
    );
  }
}

Future<bool> _isMigrationCompleted(LocalCatalogDatabase db) async {
  final row =
      await (db.select(db.localCatalogMetaRows)
            ..where((t) => t.key.equals(kLegacyProgressMigratedMetaKey)))
          .getSingleOrNull();
  return row?.value == '1';
}

Future<void> _attachAndCopyAtomically(
  LocalCatalogDatabase db,
  String legacyPath,
) async {
  final escapedPath = legacyPath.replaceAll("'", "''");
  await db.customStatement("ATTACH DATABASE '$escapedPath' AS legacy_user");
  try {
    final legacyTables = await _listAttachedTables(db, 'legacy_user');
    // 若旧库文件刚被创建尚无任何表（未完成建表/恢复），不要提前落完成标记。
    if (legacyTables.isEmpty) return;
    final copySpecs = <({String table, String colList})>[];
    for (final table in _migratedTables) {
      if (!legacyTables.contains(table)) continue;
      final destCols = await _tableColumns(db, 'main', table);
      final srcCols = await _tableColumns(db, 'legacy_user', table);
      final common = <String>[
        for (final c in destCols)
          if (srcCols.contains(c)) c,
      ];
      if (common.isEmpty) continue;
      copySpecs.add((
        table: table,
        colList: common.map((String c) => '"$c"').join(', '),
      ));
    }

    await db.transaction(() async {
      for (final spec in copySpecs) {
        await db.customStatement(
          'INSERT OR IGNORE INTO main."${spec.table}" (${spec.colList}) '
          'SELECT ${spec.colList} FROM legacy_user."${spec.table}"',
        );
      }
      await markLegacyCatalogMigrationCompleted(db);
    });
  } finally {
    try {
      await db.customStatement('DETACH DATABASE legacy_user');
    } on Exception catch (detachError) {
      AppLogger.instance.warning(
        'LocalCatalogDatabase',
        'detach legacy_user skipped',
        error: detachError,
      );
    }
  }
}

bool _isTransientBusyError(Object error) {
  final msg = error.toString().toLowerCase();
  return msg.contains('database is locked') ||
      msg.contains('database table is locked') ||
      msg.contains('sqlite_busy') ||
      msg.contains('sqlite_locked');
}

Future<Set<String>> _listAttachedTables(
  LocalCatalogDatabase db,
  String schema,
) async {
  final rows = await db
      .customSelect(
        "SELECT name FROM $schema.sqlite_master WHERE type = 'table'",
      )
      .get();
  return <String>{for (final row in rows) row.read<String>('name')};
}

Future<List<String>> _tableColumns(
  LocalCatalogDatabase db,
  String schema,
  String table,
) async {
  final rows = await db
      .customSelect('PRAGMA $schema.table_info("$table")')
      .get();
  return <String>[for (final row in rows) row.read<String>('name')];
}
