import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:yomu/src/data/local/local_tables.dart';
import 'package:yomu/src/data/sqlite_maintenance.dart';

export 'package:yomu/src/data/local/local_tables.dart';

part 'local_catalog_database.g.dart';

/// 本地与外部挂载漫画编目数据库（`local_catalog.sqlite`，ADR 0013）。
///
/// 与跨源用户阅读资产库 `ProgressDatabase`（`komga_native.sqlite`）物理分离：
/// 编目表结构演进（挂载协议、全文索引、格式字段等）独立递增本库 `schemaVersion`，
/// 绝不触碰用户阅读进度 Outbox 与阅读会话统计的迁移链。
@DriftDatabase(
  tables: <Type>[
    LocalSeriesRows,
    LocalBooksRows,
    LocalPagesRows,
    LocalBookChaptersRows,
    LocalMountedRootsRows,
    LocalCollectionsRows,
    LocalReadListsRows,
  ],
)
class LocalCatalogDatabase extends _$LocalCatalogDatabase {
  LocalCatalogDatabase(super.executor, {this.legacyProgressDbPath});

  /// 指向旧版合并用户库（`komga_native.sqlite`）的路径解析器：
  /// 首次打开空编目库时，自动以只读 `ATTACH` 将旧版 v4–v8 的 7 张 `local_*` 表无损拷贝过来。
  final FutureOr<String?> Function()? legacyProgressDbPath;

  static const List<String> _migratedTables = <String>[
    'local_series_rows',
    'local_books_rows',
    'local_pages_rows',
    'local_book_chapters_rows',
    'local_mounted_roots_rows',
    'local_collections_rows',
    'local_read_lists_rows',
  ];

  @override
  int get schemaVersion => 1;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (Migrator m) async {
      await m.createAll();
    },
    beforeOpen: (OpeningDetails details) async {
      await configureIncrementalAutoVacuum(this);
      await _migrateFromLegacyProgressDbIfNeeded();
    },
  );

  /// 回收已释放的数据库空闲页（必须在事务外调用）。
  Future<int> reclaimSpace({int? maxPages}) =>
      reclaimSqliteSpace(this, maxPages: maxPages);

  /// 整理编目库并释放磁盘空闲空间，返回估计释放的字节数。
  Future<int> compactStorage() => compactSqliteDatabase(this);

  /// 若本库当前为空且旧版 `komga_native.sqlite` 存在，则按列交集一次性无损拷贝全部 7 张编目表。
  ///
  /// 严格幂等且保守：
  /// - 本库任意核心表已有数据时直接跳过；
  /// - 动态比对 `PRAGMA table_info` 列交集，兼容从旧库 v4 / v5 / v6 / v7 / v8 任意版本直接升级；
  /// - 绝不删除旧库里的老表（保留兜底，避免热搬迁不可逆风险）。
  Future<void> _migrateFromLegacyProgressDbIfNeeded() async {
    final resolver = legacyProgressDbPath;
    if (resolver == null) return;
    try {
      final path = await resolver();
      if (path == null || path.isEmpty || !File(path).existsSync()) return;
      if (!await _isCatalogEmpty()) return;

      final escapedPath = path.replaceAll("'", "''");
      await customStatement("ATTACH DATABASE '$escapedPath' AS legacy_user");
      try {
        final legacyTables = await _listAttachedTables('legacy_user');
        if (legacyTables.isEmpty) return;

        await transaction(() async {
          for (final table in _migratedTables) {
            if (!legacyTables.contains(table)) continue;
            final destCols = await _tableColumns('main', table);
            final srcCols = await _tableColumns('legacy_user', table);
            final common = <String>[
              for (final c in destCols)
                if (srcCols.contains(c)) c,
            ];
            if (common.isEmpty) continue;
            final colList = common.map((String c) => '"$c"').join(', ');
            await customStatement(
              'INSERT OR IGNORE INTO main."$table" ($colList) '
              'SELECT $colList FROM legacy_user."$table"',
            );
          }
        });
      } finally {
        await customStatement('DETACH DATABASE legacy_user');
      }
    } on Exception catch (error) {
      // 迁移失败绝不阻塞编目库打开，下次冷启动仍可幂等重试。
      debugPrint(
        'LocalCatalogDatabase: legacy catalog migration skipped: $error',
      );
    }
  }

  Future<bool> _isCatalogEmpty() async {
    for (final table in const <String>[
      'local_series_rows',
      'local_books_rows',
      'local_mounted_roots_rows',
      'local_collections_rows',
      'local_read_lists_rows',
    ]) {
      final rows = await customSelect('SELECT 1 FROM "$table" LIMIT 1').get();
      if (rows.isNotEmpty) return false;
    }
    return true;
  }

  Future<Set<String>> _listAttachedTables(String schema) async {
    final rows = await customSelect(
      "SELECT name FROM $schema.sqlite_master WHERE type = 'table'",
    ).get();
    return <String>{for (final row in rows) row.read<String>('name')};
  }

  Future<List<String>> _tableColumns(String schema, String table) async {
    final rows = await customSelect('PRAGMA $schema.table_info("$table")')
        .get();
    return <String>[for (final row in rows) row.read<String>('name')];
  }
}
