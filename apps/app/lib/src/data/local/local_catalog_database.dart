import 'dart:async';

import 'package:drift/drift.dart';
import 'package:yomu/src/data/local/local_catalog_migration.dart';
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
    LocalCatalogMetaRows,
  ],
)
class LocalCatalogDatabase extends _$LocalCatalogDatabase {
  LocalCatalogDatabase(
    super.executor, {
    this.legacyProgressDbPath,
    this.waitForLegacyDbReady,
  });

  /// 指向旧版合并用户库（`komga_native.sqlite`）的路径解析器：
  /// 首次打开且尚未落完成标记时，以只读 `ATTACH` 将旧版 v4–v8 的 7 张 `local_*` 表无损拷贝过来。
  final FutureOr<String?> Function()? legacyProgressDbPath;

  /// 可选协调回调：在执行 `ATTACH` 迁移前等待旧库（`ProgressDatabase`）完成升级与 `VACUUM`，
  /// 消除冷启动双 Isolate 并发抢锁导致的 `SQLITE_BUSY`。
  final FutureOr<void> Function()? waitForLegacyDbReady;

  @override
  int get schemaVersion => 2;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (Migrator m) async {
      await m.createAll();
    },
    onUpgrade: (Migrator m, int from, int to) async {
      await runLocalCatalogUpgrade(this, m, from: from);
    },
    beforeOpen: (OpeningDetails details) async {
      await configureSqliteBusyTimeout(this);
      await configureIncrementalAutoVacuum(this);
      await migrateLegacyCatalogIfNeeded(this);
    },
  );

  /// 回收已释放的数据库空闲页（必须在事务外调用）。
  Future<int> reclaimSpace({int? maxPages}) =>
      reclaimSqliteSpace(this, maxPages: maxPages);

  /// 整理编目库并释放磁盘空闲空间，返回估计释放的字节数。
  Future<int> compactStorage() => compactSqliteDatabase(this);
}
