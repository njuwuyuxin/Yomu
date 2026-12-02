import 'dart:async';

import 'package:drift/drift.dart';
import 'package:yomu/src/data/progress/progress_database_migrations.dart';
import 'package:yomu/src/data/progress/user_tables.dart';
import 'package:yomu/src/data/sqlite_maintenance.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_sync/yomu_sync.dart';

export 'package:yomu/src/data/progress/progress_user_dao.dart';
export 'package:yomu/src/data/progress/user_tables.dart';

part 'progress_database.g.dart';

/// 跨源用户阅读资产数据库（`komga_native.sqlite`，ADR 0013）。
///
/// 仅包含 4 张跨源通用用户资产表：阅读进度 Outbox、置顶系列、阅读会话历史与页级书签；
/// 本地/挂载漫画编目已物理分离至 `LocalCatalogDatabase`（`local_catalog.sqlite`）。
@DriftDatabase(
  tables: <Type>[
    LocalProgress,
    PinnedSeriesRows,
    ReadingSessions,
    PageBookmarksRows,
  ],
)
class ProgressDatabase extends _$ProgressDatabase {
  ProgressDatabase(
    super.executor, {
    this.legacyCacheDbPath,
    this.defaultLegacyScope,
  });

  final FutureOr<String?> Function()? legacyCacheDbPath;
  final FutureOr<String> Function()? defaultLegacyScope;

  @override
  int get schemaVersion => 9;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (Migrator m) async {
      await m.createAll();
    },
    onUpgrade: (Migrator m, int from, int to) async {
      await runProgressDatabaseUpgrade(this, m, from: from);
    },
    beforeOpen: (OpeningDetails details) async {
      await configureSqliteBusyTimeout(this);
      await configureIncrementalAutoVacuum(this);
      await migrateProgressFromLegacyCacheIfNeeded(this);
    },
  );

  /// 确保底层数据库已完成建库/升级与 `beforeOpen`（含首次 `VACUUM`）初始化。
  ///
  /// 供 `LocalCatalogDatabase` 首次从旧版 `komga_native.sqlite` 迁出编目数据前显式等待，
  /// 消除双后台 Isolate 并发抢锁导致的 `SQLITE_BUSY`。
  Future<void> ensureReady() async {
    await customSelect('SELECT 1').get();
  }

  int _seqSeed = 0;

  static ProgressEntryState _toEntryState(LocalProgressData row) =>
      ProgressEntryState(
        bookId: row.bookId,
        page: row.page,
        completed: row.completed,
        updatedAt: row.updatedAt.toUtc(),
        serverLastModified: row.serverLastModified?.toUtc(),
        pendingSeq: row.pendingSeq,
      );

  static LocalProgressCompanion _toCompanion(
    String scope,
    ProgressEntryState entry,
  ) => LocalProgressCompanion.insert(
    scope: Value<String>(scope),
    bookId: entry.bookId,
    page: entry.page,
    completed: entry.completed,
    updatedAt: entry.updatedAt.toUtc(),
    serverLastModified: Value<DateTime?>(entry.serverLastModified?.toUtc()),
    pendingSeq: Value<int?>(entry.pendingSeq),
  );

  Future<int> enqueue(
    ProgressTarget target, {
    String scope = kLocalSourceKey,
  }) async {
    final normalizedScope = ProgressOutboxRules.normalizeScope(scope);
    return transaction<int>(() async {
      final currentRow = await record(target.bookId, scope: normalizedScope);
      final current = currentRow == null ? null : _toEntryState(currentRow);
      final now = DateTime.now().toUtc();
      final seq = ProgressOutboxRules.nextSequence(
        lastIssuedSeq: _seqSeed,
        existingPendingSeq: current?.pendingSeq,
        floorHint: now.microsecondsSinceEpoch,
      );
      _seqSeed = seq;
      final next = ProgressOutboxRules.applyEnqueue(
        target: target,
        current: current,
        seq: seq,
        now: now,
      );
      await into(localProgress)
          .insertOnConflictUpdate(_toCompanion(normalizedScope, next));
      return seq;
    });
  }

  Future<bool> ack(
    String bookId,
    int seq, {
    String scope = kLocalSourceKey,
  }) async {
    final normalizedScope = ProgressOutboxRules.normalizeScope(scope);
    return transaction<bool>(() async {
      final currentRow = await record(bookId, scope: normalizedScope);
      final next = ProgressOutboxRules.applyAck(
        current: currentRow == null ? null : _toEntryState(currentRow),
        seq: seq,
      );
      if (next == null) return false;
      await into(localProgress)
          .insertOnConflictUpdate(_toCompanion(normalizedScope, next));
      return true;
    });
  }

  Future<LocalProgressData?> record(
    String bookId, {
    String scope = kLocalSourceKey,
  }) {
    final normalizedScope = ProgressOutboxRules.normalizeScope(scope);
    return (select(localProgress)..where(
          (t) => t.scope.equals(normalizedScope) & t.bookId.equals(bookId),
        ))
        .getSingleOrNull();
  }

  Future<List<LocalProgressData>> records(
    List<String> bookIds, {
    String scope = kLocalSourceKey,
  }) async {
    if (bookIds.isEmpty) return const <LocalProgressData>[];
    final normalizedScope = ProgressOutboxRules.normalizeScope(scope);
    return (select(localProgress)..where(
          (t) => t.scope.equals(normalizedScope) & t.bookId.isIn(bookIds),
        ))
        .get();
  }

  /// 批量查询本机源书籍的领域阅读进度映射（供跨库编目视图拼装使用）。
  Future<Map<String, ReadProgress>> localReadProgressMap(
    Iterable<String> bookIds,
  ) async {
    final ids = bookIds.toSet().toList(growable: false);
    if (ids.isEmpty) return const <String, ReadProgress>{};
    final rows = await records(ids, scope: kLocalSourceKey);
    return <String, ReadProgress>{
      for (final row in rows)
        row.bookId: ReadProgress(
          page: row.page,
          completed: row.completed,
          lastModified: row.updatedAt.toUtc(),
        ),
    };
  }

  Future<List<PendingProgress>> pending({
    String scope = kLocalSourceKey,
  }) async {
    final normalizedScope = ProgressOutboxRules.normalizeScope(scope);
    final rows =
        await (select(localProgress)..where(
              (t) => t.scope.equals(normalizedScope) & t.pendingSeq.isNotNull(),
            ))
            .get();
    return ProgressOutboxRules.sortPending(<PendingProgress>[
      for (final row in rows)
        PendingProgress(
          ProgressTarget(
            bookId: row.bookId,
            page: row.page,
            completed: row.completed,
          ),
          row.pendingSeq!,
        ),
    ]);
  }

  Future<void> adoptRemote(
    String bookId,
    ReadProgress? remote, {
    String scope = kLocalSourceKey,
  }) => _applyAdoptRemote(bookId, remote, scope: scope, force: false);

  Future<void> forceAdopt(
    String bookId,
    ReadProgress? remote, {
    String scope = kLocalSourceKey,
  }) => _applyAdoptRemote(bookId, remote, scope: scope, force: true);

  Future<void> _applyAdoptRemote(
    String bookId,
    ReadProgress? remote, {
    required String scope,
    required bool force,
  }) async {
    final normalizedScope = ProgressOutboxRules.normalizeScope(scope);
    await transaction<void>(() async {
      final currentRow = await record(bookId, scope: normalizedScope);
      final plan = ProgressOutboxRules.planAdoptRemote(
        bookId: bookId,
        current: currentRow == null ? null : _toEntryState(currentRow),
        remote: remote,
        now: DateTime.now().toUtc(),
        force: force,
      );
      switch (plan.action) {
        case ProgressAdoptAction.keepLocal:
          return;
        case ProgressAdoptAction.delete:
          await (delete(localProgress)..where(
                (t) =>
                    t.scope.equals(normalizedScope) & t.bookId.equals(bookId),
              ))
              .go();
        case ProgressAdoptAction.upsert:
          await into(
            localProgress,
          ).insertOnConflictUpdate(_toCompanion(normalizedScope, plan.entry!));
      }
    });
  }

  Future<int> clearProgressScope(String scope) {
    final normalizedScope = ProgressOutboxRules.normalizeScope(scope);
    return (delete(
      localProgress,
    )..where((t) => t.scope.equals(normalizedScope))).go();
  }

  /// 清理已删除本机书籍对应的进度与书签记录（由编目仓储在删书事务后触发）。
  Future<void> purgeLocalBookAssets(Iterable<String> bookIds) async {
    final ids = bookIds.toSet().toList(growable: false);
    if (ids.isEmpty) return;
    await transaction(() async {
      await (delete(
            localProgress,
          )..where((t) => t.scope.equals(kLocalSourceKey) & t.bookId.isIn(ids)))
          .go();
      await (delete(
            pageBookmarksRows,
          )..where((t) => t.scope.equals(kLocalSourceKey) & t.bookId.isIn(ids)))
          .go();
    });
  }

  /// 取消已删除/已合并空本机系列的置顶记录（由编目仓储在删/合系列后触发）。
  Future<void> unpinLocalSeries(Iterable<String> seriesIds) async {
    final ids = seriesIds.toSet().toList(growable: false);
    if (ids.isEmpty) return;
    await (delete(pinnedSeriesRows)..where(
          (t) => t.serverId.equals(kLocalSourceKey) & t.seriesId.isIn(ids),
        ))
        .go();
  }

  /// 在超长 PDF 切分升级时按页码映射函数更新未读完的旧物理页进度。
  Future<void> remapLocalUnfinishedProgressPage(
    String bookId,
    int Function(int oldPage) remap,
  ) async {
    final existing = await record(bookId, scope: kLocalSourceKey);
    if (existing == null || existing.completed || existing.page <= 1) return;
    final nextPage = remap(existing.page);
    if (nextPage == existing.page) return;
    await (update(localProgress)..where(
          (t) => t.scope.equals(kLocalSourceKey) & t.bookId.equals(bookId),
        ))
        .write(LocalProgressCompanion(page: Value<int>(nextPage)));
  }

  Stream<Set<TableUpdate>> localProgressUpdates() =>
      tableUpdates(TableUpdateQuery.onTable(localProgress));

  /// 回收已释放的数据库空闲页（必须在事务外调用）。
  Future<int> reclaimSpace({int? maxPages}) =>
      reclaimSqliteSpace(this, maxPages: maxPages);

  /// 整理用户库并释放磁盘空闲空间，返回估计释放的字节数。
  Future<int> compactStorage() => compactSqliteDatabase(this);
}
