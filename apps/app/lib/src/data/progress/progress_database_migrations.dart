import 'dart:io';

import 'package:drift/drift.dart';
import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu_domain/yomu_domain.dart';

/// 执行 [ProgressDatabase] 从旧版本（v1–v8）到 v9（4 张纯用户资产表）的升级迁移。
///
/// v9 仅负责确保 4 张用户表结构与分区一致，不删除历史可能残留的 `local_*` 表，
/// 以便 `LocalCatalogDatabase` 首次打开时以只读 `ATTACH` 无损迁移编目数据。
Future<void> runProgressDatabaseUpgrade(
  ProgressDatabase db,
  Migrator m, {
  required int from,
}) async {
  if (from < 2) {
    await m.createTable(db.pinnedSeriesRows);
    await m.createTable(db.readingSessions);
  }
  if (from < 3) {
    final rawScope = normalizeLegacySourceKey(
      await db.defaultLegacyScope?.call(),
    );
    final escaped = rawScope.replaceAll("'", "''");
    await _upgradeLocalProgressToV3(db, escaped);
    if (from >= 2) {
      await m.addColumn(db.readingSessions, db.readingSessions.scope);
      // v2 的 reading_sessions 没有 scope 列；升级时无条件把旧行归属到迁移目标分区 rawScope。
      await db.customStatement(
        "UPDATE reading_sessions SET scope = '$escaped'",
      );
    }
  }
  if (from < 5) {
    await m.createTable(db.pageBookmarksRows);
  }
  if (from < 7) {
    await _backfillEmptyScopesToV7(db);
  }
}

Future<void> _upgradeLocalProgressToV3(
  ProgressDatabase db,
  String escapedScope,
) async {
  await db.customStatement('''
    CREATE TABLE local_progress_v3 (
      scope TEXT NOT NULL DEFAULT '',
      book_id TEXT NOT NULL,
      page INTEGER NOT NULL,
      completed INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      server_last_modified INTEGER NULL,
      pending_seq INTEGER NULL,
      PRIMARY KEY (scope, book_id)
    )
  ''');
  await db.customStatement(
    'INSERT OR REPLACE INTO local_progress_v3 '
    '(scope, book_id, page, completed, updated_at, server_last_modified, pending_seq) '
    "SELECT '$escapedScope', book_id, page, completed, updated_at, server_last_modified, pending_seq "
    'FROM local_progress',
  );
  await db.customStatement('DROP TABLE local_progress');
  await db.customStatement(
    'ALTER TABLE local_progress_v3 RENAME TO local_progress',
  );
}

Future<void> _backfillEmptyScopesToV7(ProgressDatabase db) async {
  const escapedLocal = kLocalSourceKey;
  await db.customStatement('''
    UPDATE local_progress
    SET
      page = (SELECT e.page FROM local_progress e WHERE e.scope = '' AND e.book_id = local_progress.book_id),
      completed = (SELECT e.completed FROM local_progress e WHERE e.scope = '' AND e.book_id = local_progress.book_id),
      updated_at = (SELECT e.updated_at FROM local_progress e WHERE e.scope = '' AND e.book_id = local_progress.book_id),
      server_last_modified = (SELECT e.server_last_modified FROM local_progress e WHERE e.scope = '' AND e.book_id = local_progress.book_id),
      pending_seq = COALESCE(
        (SELECT e.pending_seq FROM local_progress e WHERE e.scope = '' AND e.book_id = local_progress.book_id),
        pending_seq
      )
    WHERE scope = '$escapedLocal'
      AND EXISTS (
        SELECT 1 FROM local_progress e
        WHERE e.scope = ''
          AND e.book_id = local_progress.book_id
          AND e.updated_at > local_progress.updated_at
      )
  ''');
  await db.customStatement(
    'INSERT OR IGNORE INTO local_progress '
    '(scope, book_id, page, completed, updated_at, server_last_modified, pending_seq) '
    "SELECT '$escapedLocal', book_id, page, completed, updated_at, server_last_modified, pending_seq "
    "FROM local_progress WHERE scope = ''",
  );
  await db.customStatement("DELETE FROM local_progress WHERE scope = ''");

  await db.customStatement(
    "UPDATE reading_sessions SET scope = '$escapedLocal' WHERE scope = ''",
  );

  await db.customStatement('''
    UPDATE pinned_series_rows
    SET created_at = (
      SELECT e.created_at FROM pinned_series_rows e
      WHERE e.server_id = '' AND e.series_id = pinned_series_rows.series_id
    )
    WHERE server_id = '$escapedLocal'
      AND EXISTS (
        SELECT 1 FROM pinned_series_rows e
        WHERE e.server_id = ''
          AND e.series_id = pinned_series_rows.series_id
          AND e.created_at > pinned_series_rows.created_at
      )
  ''');
  await db.customStatement(
    'INSERT OR IGNORE INTO pinned_series_rows (server_id, series_id, created_at) '
    "SELECT '$escapedLocal', series_id, created_at "
    "FROM pinned_series_rows WHERE server_id = ''",
  );
  await db.customStatement(
    "DELETE FROM pinned_series_rows WHERE server_id = ''",
  );

  await db.customStatement('''
    UPDATE page_bookmarks_rows
    SET
      note = (SELECT e.note FROM page_bookmarks_rows e WHERE e.scope = '' AND e.book_id = page_bookmarks_rows.book_id AND e.page = page_bookmarks_rows.page),
      created_at = (SELECT e.created_at FROM page_bookmarks_rows e WHERE e.scope = '' AND e.book_id = page_bookmarks_rows.book_id AND e.page = page_bookmarks_rows.page)
    WHERE scope = '$escapedLocal'
      AND EXISTS (
        SELECT 1 FROM page_bookmarks_rows e
        WHERE e.scope = ''
          AND e.book_id = page_bookmarks_rows.book_id
          AND e.page = page_bookmarks_rows.page
          AND e.created_at > page_bookmarks_rows.created_at
      )
  ''');
  await db.customStatement(
    'INSERT OR IGNORE INTO page_bookmarks_rows '
    '(scope, book_id, page, note, created_at) '
    "SELECT '$escapedLocal', book_id, page, note, created_at "
    "FROM page_bookmarks_rows WHERE scope = ''",
  );
  await db.customStatement("DELETE FROM page_bookmarks_rows WHERE scope = ''");
}

/// 将早期版本曾存放在 `komga_cache.sqlite` 的置顶与阅读会话无损迁回用户库。
Future<void> migrateProgressFromLegacyCacheIfNeeded(ProgressDatabase db) async {
  final resolver = db.legacyCacheDbPath;
  if (resolver == null) return;
  try {
    final path = await resolver();
    if (path == null || path.isEmpty || !File(path).existsSync()) return;
    final escapedPath = path.replaceAll("'", "''");
    final effectiveScope = normalizeLegacySourceKey(
      await db.defaultLegacyScope?.call(),
    );
    final escapedScope = effectiveScope.replaceAll("'", "''");
    await db.customStatement("ATTACH DATABASE '$escapedPath' AS legacy_cache");
    try {
      final tablesRows = await db
          .customSelect(
            'SELECT name FROM legacy_cache.sqlite_master '
            "WHERE type = 'table' AND name IN ('pinned_series_rows', 'reading_sessions')",
          )
          .get();
      final legacyTables = <String>{
        for (final row in tablesRows) row.read<String>('name'),
      };
      if (legacyTables.contains('pinned_series_rows')) {
        await db.customStatement(
          'INSERT OR IGNORE INTO pinned_series_rows (server_id, series_id, created_at) '
          'SELECT server_id, series_id, created_at FROM legacy_cache.pinned_series_rows',
        );
        await _tryDropLegacy(db, 'pinned_series_rows');
      }
      if (legacyTables.contains('reading_sessions')) {
        await db.customStatement(
          'INSERT OR IGNORE INTO reading_sessions '
          '(id, scope, book_id, series_id, book_name, started_at, ended_at, duration_ms, start_page, end_page, completed) '
          "SELECT id, '$escapedScope', book_id, series_id, book_name, started_at, ended_at, duration_ms, start_page, end_page, completed "
          'FROM legacy_cache.reading_sessions',
        );
        await _tryDropLegacy(db, 'reading_sessions');
      }
    } finally {
      await db.customStatement('DETACH DATABASE legacy_cache');
    }
  } on Exception catch (error) {
    AppLogger.instance.warning(
      'ProgressDatabase',
      'legacy cache migration skipped',
      error: error,
    );
  }
}

Future<void> _tryDropLegacy(ProgressDatabase db, String table) async {
  try {
    await db.customStatement('DROP TABLE IF EXISTS legacy_cache.$table');
  } on Exception catch (error) {
    AppLogger.instance.warning(
      'ProgressDatabase',
      'drop legacy table $table skipped',
      error: error,
    );
  }
}
