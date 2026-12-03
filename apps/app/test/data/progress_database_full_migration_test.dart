import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:yomu/src/data/cache/http_cache_database.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/local/local_catalog_migration.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/progress/bookmarks_dao.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu/src/data/sqlite_maintenance.dart';
import 'package:yomu_domain/yomu_domain.dart';

typedef _ColumnSpec = ({String name, String type, bool notNull, int pk});

/// 读取 SQLite 文件内全部用户表及每列结构，用于比对升级库与全新建库的一致性。
Map<String, Map<String, _ColumnSpec>> _inspectSchema(File dbFile) {
  final raw = sqlite.sqlite3.open(dbFile.path);
  try {
    final tableRows = raw.select(
      "SELECT name FROM sqlite_master WHERE type = 'table' "
      "AND name NOT LIKE 'sqlite_%' ORDER BY name",
    );
    final schema = <String, Map<String, _ColumnSpec>>{};
    for (final row in tableRows) {
      final table = row['name'] as String;
      final cols = raw.select('PRAGMA table_info("$table")');
      schema[table] = <String, _ColumnSpec>{
        for (final c in cols)
          c['name'] as String: (
            name: c['name'] as String,
            type: (c['type'] as String).toUpperCase(),
            notNull: (c['notnull'] as int) != 0,
            pk: c['pk'] as int,
          ),
      };
    }
    return schema;
  } finally {
    raw.close();
  }
}

void _assertSchemaMatchesFresh(
  Map<String, Map<String, _ColumnSpec>> migrated,
  Map<String, Map<String, _ColumnSpec>> fresh, {
  required String label,
  bool allowExtraLegacyTables = false,
}) {
  if (allowExtraLegacyTables) {
    expect(
      migrated.keys.toSet(),
      containsAll(fresh.keys),
      reason: '$label 升级后必须包含全新建库的全部用户表',
    );
  } else {
    expect(
      migrated.keys.toSet(),
      fresh.keys.toSet(),
      reason: '$label 升级后表集合必须与全新建库完全一致',
    );
  }
  for (final table in fresh.keys) {
    final expectedCols = fresh[table]!;
    final actualCols = migrated[table]!;
    expect(
      actualCols.keys.toSet(),
      expectedCols.keys.toSet(),
      reason: '$label 表 $table 列集合必须与全新建库一致',
    );
    for (final col in expectedCols.keys) {
      expect(
        actualCols[col],
        expectedCols[col],
        reason: '$label 表 $table.$col 约束/类型/主键必须与全新建库一致',
      );
    }
  }
}

void _seedV1(File dbFile) {
  final raw = sqlite.sqlite3.open(dbFile.path);
  raw.execute('''
    CREATE TABLE local_progress (
      book_id TEXT NOT NULL PRIMARY KEY,
      page INTEGER NOT NULL,
      completed INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      server_last_modified INTEGER NULL,
      pending_seq INTEGER NULL
    );
    INSERT INTO local_progress (book_id, page, completed, updated_at, pending_seq)
    VALUES ('b-v1', 9, 0, 1700000100, 7);
    PRAGMA user_version = 1;
  ''');
  raw.close();
}

void _seedV2(File dbFile) {
  _seedV1(dbFile);
  final raw = sqlite.sqlite3.open(dbFile.path);
  raw.execute('''
    CREATE TABLE pinned_series_rows (
      server_id TEXT NOT NULL,
      series_id TEXT NOT NULL,
      created_at INTEGER NOT NULL,
      PRIMARY KEY (server_id, series_id)
    );
    CREATE TABLE reading_sessions (
      id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
      book_id TEXT NOT NULL,
      series_id TEXT NOT NULL,
      book_name TEXT NOT NULL DEFAULT '',
      started_at INTEGER NOT NULL,
      ended_at INTEGER NOT NULL,
      duration_ms INTEGER NOT NULL,
      start_page INTEGER NOT NULL DEFAULT 1,
      end_page INTEGER NOT NULL DEFAULT 1,
      completed INTEGER NOT NULL DEFAULT 0
    );
    INSERT INTO pinned_series_rows (server_id, series_id, created_at)
    VALUES ('https://legacy.komga', 's-v2', 1700000200);
    INSERT INTO reading_sessions
      (book_id, series_id, book_name, started_at, ended_at, duration_ms)
    VALUES ('b-v2', 's-v2', 'V2 Vol.1', 1700000200, 1700000500, 300000);
    PRAGMA user_version = 2;
  ''');
  raw.close();
}

void _seedV3(File dbFile) {
  final raw = sqlite.sqlite3.open(dbFile.path);
  raw.execute('''
    CREATE TABLE local_progress (
      scope TEXT NOT NULL DEFAULT '',
      book_id TEXT NOT NULL,
      page INTEGER NOT NULL,
      completed INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      server_last_modified INTEGER NULL,
      pending_seq INTEGER NULL,
      PRIMARY KEY (scope, book_id)
    );
    CREATE TABLE pinned_series_rows (
      server_id TEXT NOT NULL,
      series_id TEXT NOT NULL,
      created_at INTEGER NOT NULL,
      PRIMARY KEY (server_id, series_id)
    );
    CREATE TABLE reading_sessions (
      id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
      scope TEXT NOT NULL DEFAULT '',
      book_id TEXT NOT NULL,
      series_id TEXT NOT NULL,
      book_name TEXT NOT NULL DEFAULT '',
      started_at INTEGER NOT NULL,
      ended_at INTEGER NOT NULL,
      duration_ms INTEGER NOT NULL,
      start_page INTEGER NOT NULL DEFAULT 1,
      end_page INTEGER NOT NULL DEFAULT 1,
      completed INTEGER NOT NULL DEFAULT 0
    );
    INSERT INTO local_progress (scope, book_id, page, completed, updated_at)
    VALUES ('https://v3.komga', 'b-v3', 12, 0, 1700000300);
    PRAGMA user_version = 3;
  ''');
  raw.close();
}

void _seedV4(File dbFile) {
  _seedV3(dbFile);
  final raw = sqlite.sqlite3.open(dbFile.path);
  raw.execute('''
    CREATE TABLE local_series_rows (
      id TEXT NOT NULL PRIMARY KEY,
      title TEXT NOT NULL,
      title_sort TEXT NOT NULL,
      summary TEXT NOT NULL DEFAULT '',
      publisher TEXT NOT NULL DEFAULT '',
      authors_json TEXT NOT NULL DEFAULT '[]',
      tags_json TEXT NOT NULL DEFAULT '[]',
      reading_direction TEXT NOT NULL DEFAULT 'unknown',
      cover_book_id TEXT NULL,
      custom_cover_path TEXT NULL,
      metadata_locked INTEGER NOT NULL DEFAULT 0,
      release_date INTEGER NULL,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL
    );
    CREATE TABLE local_books_rows (
      id TEXT NOT NULL PRIMARY KEY,
      series_id TEXT NOT NULL,
      name TEXT NOT NULL,
      number TEXT NOT NULL DEFAULT '',
      number_sort REAL NOT NULL DEFAULT 0.0,
      pages_count INTEGER NOT NULL,
      size_bytes INTEGER NOT NULL,
      storage_kind TEXT NOT NULL,
      relative_path TEXT NOT NULL,
      cover_thumb_path TEXT NULL,
      release_date INTEGER NULL,
      created_at INTEGER NOT NULL
    );
    CREATE TABLE local_pages_rows (
      book_id TEXT NOT NULL,
      page_number INTEGER NOT NULL,
      entry_name TEXT NOT NULL,
      local_header_offset INTEGER NOT NULL DEFAULT 0,
      compressed_size INTEGER NOT NULL DEFAULT 0,
      uncompressed_size INTEGER NOT NULL DEFAULT 0,
      compression_method INTEGER NOT NULL DEFAULT 0,
      width INTEGER NULL,
      height INTEGER NULL,
      media_type TEXT NULL,
      PRIMARY KEY (book_id, page_number)
    );
    CREATE TABLE local_collections_rows (
      id TEXT NOT NULL PRIMARY KEY,
      name TEXT NOT NULL,
      ordered INTEGER NOT NULL DEFAULT 0,
      series_ids_json TEXT NOT NULL DEFAULT '[]',
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL
    );
    CREATE TABLE local_read_lists_rows (
      id TEXT NOT NULL PRIMARY KEY,
      name TEXT NOT NULL,
      summary TEXT NOT NULL DEFAULT '',
      ordered INTEGER NOT NULL DEFAULT 0,
      book_ids_json TEXT NOT NULL DEFAULT '[]',
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL
    );
    INSERT INTO local_series_rows (id, title, title_sort, created_at, updated_at)
    VALUES ('local:s-v4', 'V4 Manga', 'v4 manga', 1700000400, 1700000400);
    INSERT INTO local_books_rows
      (id, series_id, name, pages_count, size_bytes, storage_kind, relative_path, created_at)
    VALUES
      ('local:b-v4', 'local:s-v4', 'Vol. 1', 24, 4096, 'zip', 'books/v4/vol1.cbz', 1700000400);
    PRAGMA user_version = 4;
  ''');
  raw.close();
}

void _seedV5(File dbFile) {
  _seedV4(dbFile);
  final raw = sqlite.sqlite3.open(dbFile.path);
  raw.execute('''
    CREATE TABLE local_book_chapters_rows (
      book_id TEXT NOT NULL,
      chapter_index INTEGER NOT NULL,
      title TEXT NOT NULL,
      start_page INTEGER NOT NULL,
      PRIMARY KEY (book_id, chapter_index)
    );
    CREATE TABLE page_bookmarks_rows (
      scope TEXT NOT NULL DEFAULT '',
      book_id TEXT NOT NULL,
      page INTEGER NOT NULL,
      note TEXT NOT NULL DEFAULT '',
      created_at INTEGER NOT NULL,
      PRIMARY KEY (scope, book_id, page)
    );
    INSERT INTO page_bookmarks_rows (scope, book_id, page, note, created_at)
    VALUES ('local://device', 'local:b-v4', 5, 'Favorite spread', 1700000500);
    PRAGMA user_version = 5;
  ''');
  raw.close();
}

void _seedV7(File dbFile) {
  _seedV5(dbFile);
  final raw = sqlite.sqlite3.open(dbFile.path);
  raw.execute('''
    ALTER TABLE local_books_rows ADD COLUMN mount_root_id TEXT NULL;
    ALTER TABLE local_books_rows ADD COLUMN source_relative_path TEXT NULL;
    ALTER TABLE local_books_rows ADD COLUMN source_modified_ms INTEGER NULL;
    ALTER TABLE local_books_rows ADD COLUMN is_cloud_placeholder INTEGER NOT NULL DEFAULT 0;
    CREATE TABLE local_mounted_roots_rows (
      id TEXT NOT NULL PRIMARY KEY,
      display_name TEXT NOT NULL,
      uri_or_bookmark TEXT NOT NULL,
      kind TEXT NOT NULL,
      enabled INTEGER NOT NULL DEFAULT 1,
      has_nomedia INTEGER NOT NULL DEFAULT 0,
      last_scanned_at INTEGER NULL,
      books_count INTEGER NOT NULL DEFAULT 0,
      created_at INTEGER NOT NULL
    );
    INSERT INTO local_mounted_roots_rows
      (id, display_name, uri_or_bookmark, kind, created_at)
    VALUES ('root-v7', 'SD', '/sdcard/comics', 'localDirectory', 1700000700);
    PRAGMA user_version = 7;
  ''');
  raw.close();
}

void main() {
  group('P2-3 ProgressDatabase 全链路迁移（v1/v2/v3/v4/v5 → v6）与 Schema 快照校验', () {
    late Directory tempDir;
    late Map<String, Map<String, _ColumnSpec>> freshSchema;

    setUp(() async {
      tempDir = Directory.systemTemp.createTempSync('yomu_full_mig_');
      final freshFile = File('${tempDir.path}/fresh_v6.sqlite');
      final freshDb = ProgressDatabase(NativeDatabase(freshFile));
      await freshDb.pinnedSeries('any');
      await freshDb.close();
      freshSchema = _inspectSchema(freshFile);
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('v1 → v9 全链路升级：保留旧进度并回填 scope，4 张用户表列结构与全新建库 100% 一致', () async {
      final dbFile = File('${tempDir.path}/v1.sqlite');
      _seedV1(dbFile);

      final db = ProgressDatabase(
        NativeDatabase(dbFile),
        defaultLegacyScope: () => 'https://legacy.komga',
      );
      final rec = await db.record('b-v1', scope: 'https://legacy.komga');
      expect(rec?.page, 9);
      expect(rec?.pendingSeq, 7);

      // 验证升级后用户资产表均可正常读写
      final bookmarksDao = BookmarksDao(db);
      await bookmarksDao.togglePageBookmark(
        scope: kLocalSourceKey,
        bookId: 'b-new',
        page: 3,
      );
      expect(
        await bookmarksDao.pageBookmarks(
          scope: kLocalSourceKey,
          bookId: 'b-new',
        ),
        hasLength(1),
      );
      await db.close();

      _assertSchemaMatchesFresh(
        _inspectSchema(dbFile),
        freshSchema,
        label: 'v1→v9',
      );
    });

    test('v2 → v9 全链路升级：保留置顶与会话并回填 reading_sessions.scope，表列完全一致', () async {
      final dbFile = File('${tempDir.path}/v2.sqlite');
      _seedV2(dbFile);

      final db = ProgressDatabase(
        NativeDatabase(dbFile),
        defaultLegacyScope: () => 'https://legacy.komga',
      );
      expect(await db.pinnedSeries('https://legacy.komga'), <String>['s-v2']);
      final sessions = await db.readingSessionList(
        scope: 'https://legacy.komga',
      );
      expect(sessions, hasLength(1));
      expect(sessions.single.scope, 'https://legacy.komga');
      await db.close();

      _assertSchemaMatchesFresh(
        _inspectSchema(dbFile),
        freshSchema,
        label: 'v2→v9',
      );
    });

    test('v3 → v9 全链路升级：保留分区进度并补齐书签表，表列完全一致', () async {
      final dbFile = File('${tempDir.path}/v3.sqlite');
      _seedV3(dbFile);

      final db = ProgressDatabase(NativeDatabase(dbFile));
      final rec = await db.record('b-v3', scope: 'https://v3.komga');
      expect(rec?.page, 12);
      await db.close();

      _assertSchemaMatchesFresh(
        _inspectSchema(dbFile),
        freshSchema,
        label: 'v3→v9',
      );
    });

    test(
      'v4 → v9 + LocalCatalogDatabase 无损拆库迁移：保留用户表并完整迁移 v4 编目表且幂等',
      () async {
        final dbFile = File('${tempDir.path}/v4.sqlite');
        final catalogFile = File('${tempDir.path}/v4_catalog.sqlite');
        _seedV4(dbFile);

        final db = ProgressDatabase(NativeDatabase(dbFile));
        expect(await db.record('b-v3', scope: 'https://v3.komga'), isNotNull);
        await db.close();

        final catalogDb = LocalCatalogDatabase(
          NativeDatabase(catalogFile),
          legacyProgressDbPath: () => dbFile.path,
        );
        final bookRow = await catalogDb.localBookRowById('local:b-v4');
        expect(bookRow?.name, 'Vol. 1');
        expect(bookRow?.mountRootId, isNull);
        expect(bookRow?.isCloudPlaceholder, isFalse);
        await catalogDb.close();

        // 再次打开验证幂等不重复插入/不报错
        final reopened = LocalCatalogDatabase(
          NativeDatabase(catalogFile),
          legacyProgressDbPath: () => dbFile.path,
        );
        expect(await reopened.localBookRowById('local:b-v4'), isNotNull);
        await reopened.close();

        _assertSchemaMatchesFresh(
          _inspectSchema(dbFile),
          freshSchema,
          label: 'v4→v9',
          allowExtraLegacyTables: true,
        );
      },
    );

    test('v5 → v9 + LocalCatalogDatabase 无损迁移：保留书签与本地书籍', () async {
      final dbFile = File('${tempDir.path}/v5.sqlite');
      final catalogFile = File('${tempDir.path}/v5_catalog.sqlite');
      _seedV5(dbFile);

      final db = ProgressDatabase(NativeDatabase(dbFile));
      final bookmarks = await BookmarksDao(db)
          .pageBookmarks(scope: kLocalSourceKey, bookId: 'local:b-v4');
      expect(bookmarks, hasLength(1));
      expect(bookmarks.single.page, 5);
      await db.close();

      final catalogDb = LocalCatalogDatabase(
        NativeDatabase(catalogFile),
        legacyProgressDbPath: () => dbFile.path,
      );
      expect(await catalogDb.localBookRowById('local:b-v4'), isNotNull);
      await catalogDb.close();

      _assertSchemaMatchesFresh(
        _inspectSchema(dbFile),
        freshSchema,
        label: 'v5→v9',
        allowExtraLegacyTables: true,
      );
    });

    test('v7 → v9 + LocalCatalogDatabase 无损迁移：保留已有挂载根与本地书并对齐新列', () async {
      final dbFile = File('${tempDir.path}/v7.sqlite');
      final catalogFile = File('${tempDir.path}/v7_catalog.sqlite');
      _seedV7(dbFile);

      final db = ProgressDatabase(NativeDatabase(dbFile));
      await db.close();

      final catalogDb = LocalCatalogDatabase(
        NativeDatabase(catalogFile),
        legacyProgressDbPath: () => dbFile.path,
      );
      final root = await catalogDb.mountedRootById('root-v7');
      expect(root?.displayName, 'SD');
      expect(root?.configJson, isNull);
      final book = await catalogDb.localBookRowById('local:b-v4');
      expect(book?.sourceEtag, isNull);
      await catalogDb.close();

      _assertSchemaMatchesFresh(
        _inspectSchema(dbFile),
        freshSchema,
        label: 'v7→v9',
        allowExtraLegacyTables: true,
      );
    });

    test('高并发冷启动（双后台 Isolate + auto_vacuum=0 大库 VACUUM）下无损迁移且零 SQLITE_BUSY 丢失', () async {
      final dbFile = File('${tempDir.path}/concurrent_v8.sqlite');
      final catalogFile = File('${tempDir.path}/concurrent_catalog.sqlite');
      _seedV7(dbFile);

      // 构造更接近线上老用户（v0.2.5 / v8）的较大库：auto_vacuum=NONE + 40 系列 / 80 书 / 3200 页，
      // 让 ProgressDatabase 首次打开时必然执行耗时较长的 onUpgrade + VACUUM 排他锁。
      final raw = sqlite.sqlite3.open(dbFile.path);
      raw.execute('PRAGMA auto_vacuum = NONE;');
      raw.execute(
        'ALTER TABLE local_books_rows ADD COLUMN source_etag TEXT NULL;',
      );
      raw.execute(
        'ALTER TABLE local_mounted_roots_rows ADD COLUMN config_json TEXT NULL;',
      );
      raw.execute('BEGIN');
      for (var s = 0; s < 40; s++) {
        raw.execute(
          'INSERT INTO local_series_rows (id, title, title_sort, created_at, updated_at) '
          "VALUES ('local:s_$s', 'Series $s', 'series $s', 1700001000, 1700001000)",
        );
        for (var v = 0; v < 2; v++) {
          final bookId = 'local:b_${s}_$v';
          raw.execute(
            'INSERT INTO local_books_rows '
            '(id, series_id, name, pages_count, size_bytes, storage_kind, relative_path, mount_root_id, source_etag, created_at) '
            "VALUES ('$bookId', 'local:s_$s', 'Vol.${v + 1}', 40, 8192, 'saf_zip', 'content://tree/$s/$v.cbz', 'root-v7', 'etag-$s-$v', 1700001000)",
          );
          for (var p = 1; p <= 40; p++) {
            raw.execute(
              'INSERT INTO local_pages_rows (book_id, page_number, entry_name, uncompressed_size) '
              "VALUES ('$bookId', $p, 'chapter_01/page_${p.toString().padLeft(4, '0')}.jpg', 204800)",
            );
          }
        }
      }
      raw.execute(
        'INSERT INTO local_collections_rows (id, name, series_ids_json, created_at, updated_at) '
        "VALUES ('local:col_1', 'Favorites', '[\"local:s_0\"]', 1700001000, 1700001000)",
      );
      raw.execute(
        'INSERT INTO local_read_lists_rows (id, name, book_ids_json, created_at, updated_at) '
        "VALUES ('local:rl_1', 'Weekend', '[\"local:b_0_0\"]', 1700001000, 1700001000)",
      );
      raw.execute('PRAGMA user_version = 8;');
      raw.execute('COMMIT');
      raw.close();

      // 模拟生产装配根：双 NativeDatabase.createInBackground 并发冷启动打开。
      final progressDb = ProgressDatabase(
        NativeDatabase.createInBackground(
          dbFile,
          setup: (rawDb) {
            rawDb.execute('PRAGMA busy_timeout = $kSqliteBusyTimeoutMs');
          },
        ),
      );
      final catalogDb = LocalCatalogDatabase(
        NativeDatabase.createInBackground(
          catalogFile,
          setup: (rawDb) {
            rawDb.execute('PRAGMA busy_timeout = $kSqliteBusyTimeoutMs');
          },
        ),
        legacyProgressDbPath: () => dbFile.path,
        waitForLegacyDbReady: progressDb.ensureReady,
      );
      addTearDown(progressDb.close);
      addTearDown(catalogDb.close);

      // 同时触发双库打开与查询（并发抢占冷启动窗口）
      final results = await Future.wait<Object?>(<Future<Object?>>[
        progressDb.record('b-v3', scope: 'https://v3.komga'),
        catalogDb.select(catalogDb.localSeriesRows).get(),
        catalogDb.select(catalogDb.localBooksRows).get(),
        catalogDb.select(catalogDb.localPagesRows).get(),
        catalogDb.allMountedRoots(),
        catalogDb.select(catalogDb.localCollectionsRows).get(),
        catalogDb.select(catalogDb.localReadListsRows).get(),
        catalogDb.select(catalogDb.localCatalogMetaRows).get(),
      ]);

      expect(results[0], isNotNull);
      expect((results[1]! as List<Object?>), hasLength(41)); // 1 v4 + 40 new
      expect((results[2]! as List<Object?>), hasLength(81)); // 1 v4 + 80 new
      expect((results[3]! as List<Object?>), hasLength(3200));
      expect((results[4]! as List<Object?>), hasLength(1));
      expect((results[5]! as List<Object?>), hasLength(1));
      expect((results[6]! as List<Object?>), hasLength(1));
      final metaRows = results[7]! as List<LocalCatalogMetaRow>;
      expect(
        metaRows.any(
          (r) => r.key == kLegacyProgressMigratedMetaKey && r.value == '1',
        ),
        isTrue,
      );
    });

    test('已迁移后用户主动清空本地书库，再次冷启动绝不从旧库幽灵复活', () async {
      final dbFile = File('${tempDir.path}/no_zombie_legacy.sqlite');
      final catalogFile = File('${tempDir.path}/no_zombie_catalog.sqlite');
      _seedV7(dbFile);

      final firstOpen = LocalCatalogDatabase(
        NativeDatabase(catalogFile),
        legacyProgressDbPath: () => dbFile.path,
      );
      expect(await firstOpen.localBookRowById('local:b-v4'), isNotNull);
      expect(await firstOpen.mountedRootById('root-v7'), isNotNull);

      // 模拟用户删光所有本地漫画并卸载外部挂载根
      await firstOpen.delete(firstOpen.localBooksRows).go();
      await firstOpen.delete(firstOpen.localSeriesRows).go();
      await firstOpen.delete(firstOpen.localMountedRootsRows).go();
      await firstOpen.close();

      // 旧库里的 local_* 兜底表仍在，但因已完成标记已落盘，重启后绝不复活已删除记录
      final reopened = LocalCatalogDatabase(
        NativeDatabase(catalogFile),
        legacyProgressDbPath: () => dbFile.path,
      );
      addTearDown(reopened.close);
      expect(await reopened.select(reopened.localSeriesRows).get(), isEmpty);
      expect(await reopened.select(reopened.localBooksRows).get(), isEmpty);
      expect(await reopened.allMountedRoots(), isEmpty);
    });

    test('未落标状态下即使新库已有新建记录，下次启动仍以 INSERT OR IGNORE 无损补迁旧数据', () async {
      final dbFile = File('${tempDir.path}/recover_legacy.sqlite');
      final catalogFile = File('${tempDir.path}/recover_catalog.sqlite');
      _seedV7(dbFile);

      // 1) 先以无旧库路径建好新库，写入 1 本用户新导入的书（模拟首启迁移延期后用户又导了新书），
      //    并清除完成标记模拟未落标状态。
      final setupDb = LocalCatalogDatabase(NativeDatabase(catalogFile));
      await setupDb
          .into(setupDb.localSeriesRows)
          .insert(
            LocalSeriesRowsCompanion.insert(
              id: 'local:s-new',
              title: 'New Manga',
              titleSort: 'new manga',
              createdAt: DateTime.utc(2026, 12, 2),
              updatedAt: DateTime.utc(2026, 12, 2),
            ),
          );
      await setupDb
          .into(setupDb.localBooksRows)
          .insert(
            LocalBooksRowsCompanion.insert(
              id: 'local:b-new',
              seriesId: 'local:s-new',
              name: 'New Vol.1',
              pagesCount: 10,
              sizeBytes: 1024,
              storageKind: 'zip',
              relativePath: 'new/vol1.cbz',
              createdAt: DateTime.utc(2026, 12, 2),
            ),
          );
      await setupDb.delete(setupDb.localCatalogMetaRows).go();
      await setupDb.close();

      // 2) 下次冷启动带上 legacyProgressDbPath：必须同时保留新书并完整补迁旧书与旧挂载根
      final recovered = LocalCatalogDatabase(
        NativeDatabase(catalogFile),
        legacyProgressDbPath: () => dbFile.path,
      );
      addTearDown(recovered.close);
      expect(await recovered.localBookRowById('local:b-new'), isNotNull);
      expect(await recovered.localBookRowById('local:b-v4'), isNotNull);
      expect(await recovered.mountedRootById('root-v7'), isNotNull);
      final meta = await recovered.select(recovered.localCatalogMetaRows).get();
      expect(
        meta.any(
          (r) => r.key == kLegacyProgressMigratedMetaKey && r.value == '1',
        ),
        isTrue,
      );
    });

    test('LocalCatalogDatabase v1 → v2 升级：非空 v1 直接落标不复活删掉的旧书，空 v1 自动补迁', () async {
      final legacyFile = File('${tempDir.path}/v1_upgrade_legacy.sqlite');
      _seedV7(legacyFile);

      void seedCatalogV1(File file, {required bool withSeriesRow}) {
        final raw = sqlite.sqlite3.open(file.path);
        raw.execute('''
          CREATE TABLE local_series_rows (
            id TEXT NOT NULL PRIMARY KEY,
            title TEXT NOT NULL,
            title_sort TEXT NOT NULL,
            summary TEXT NOT NULL DEFAULT '',
            publisher TEXT NOT NULL DEFAULT '',
            authors_json TEXT NOT NULL DEFAULT '[]',
            tags_json TEXT NOT NULL DEFAULT '[]',
            reading_direction TEXT NOT NULL DEFAULT 'unknown',
            cover_book_id TEXT NULL,
            custom_cover_path TEXT NULL,
            metadata_locked INTEGER NOT NULL DEFAULT 0,
            release_date INTEGER NULL,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
          );
          CREATE TABLE local_books_rows (
            id TEXT NOT NULL PRIMARY KEY,
            series_id TEXT NOT NULL,
            name TEXT NOT NULL,
            number TEXT NOT NULL DEFAULT '',
            number_sort REAL NOT NULL DEFAULT 0.0,
            pages_count INTEGER NOT NULL,
            size_bytes INTEGER NOT NULL,
            storage_kind TEXT NOT NULL,
            relative_path TEXT NOT NULL,
            cover_thumb_path TEXT NULL,
            mount_root_id TEXT NULL,
            source_relative_path TEXT NULL,
            source_modified_ms INTEGER NULL,
            source_etag TEXT NULL,
            is_cloud_placeholder INTEGER NOT NULL DEFAULT 0,
            release_date INTEGER NULL,
            created_at INTEGER NOT NULL
          );
          CREATE TABLE local_pages_rows (
            book_id TEXT NOT NULL,
            page_number INTEGER NOT NULL,
            entry_name TEXT NOT NULL,
            local_header_offset INTEGER NOT NULL DEFAULT 0,
            compressed_size INTEGER NOT NULL DEFAULT 0,
            uncompressed_size INTEGER NOT NULL DEFAULT 0,
            compression_method INTEGER NOT NULL DEFAULT 0,
            width INTEGER NULL,
            height INTEGER NULL,
            media_type TEXT NULL,
            PRIMARY KEY (book_id, page_number)
          );
          CREATE TABLE local_book_chapters_rows (
            book_id TEXT NOT NULL,
            chapter_index INTEGER NOT NULL,
            title TEXT NOT NULL,
            start_page INTEGER NOT NULL,
            PRIMARY KEY (book_id, chapter_index)
          );
          CREATE TABLE local_mounted_roots_rows (
            id TEXT NOT NULL PRIMARY KEY,
            display_name TEXT NOT NULL,
            uri_or_bookmark TEXT NOT NULL,
            kind TEXT NOT NULL,
            config_json TEXT NULL,
            enabled INTEGER NOT NULL DEFAULT 1,
            has_nomedia INTEGER NOT NULL DEFAULT 0,
            last_scanned_at INTEGER NULL,
            books_count INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL
          );
          CREATE TABLE local_collections_rows (
            id TEXT NOT NULL PRIMARY KEY,
            name TEXT NOT NULL,
            ordered INTEGER NOT NULL DEFAULT 0,
            series_ids_json TEXT NOT NULL DEFAULT '[]',
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
          );
          CREATE TABLE local_read_lists_rows (
            id TEXT NOT NULL PRIMARY KEY,
            name TEXT NOT NULL,
            summary TEXT NOT NULL DEFAULT '',
            ordered INTEGER NOT NULL DEFAULT 0,
            book_ids_json TEXT NOT NULL DEFAULT '[]',
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
          );
        ''');
        if (withSeriesRow) {
          raw.execute(
            'INSERT INTO local_series_rows (id, title, title_sort, created_at, updated_at) '
            "VALUES ('local:s-kept', 'Kept', 'kept', 1700001000, 1700001000);",
          );
        }
        raw.execute('PRAGMA user_version = 1;');
        raw.close();
      }

      // Case A: 非空 v1 升 v2（说明 v1 已迁移过且用户删了旧书 local:b-v4）→ 直接落标，不复活旧书
      final nonEmptyV1 = File('${tempDir.path}/v1_nonempty.sqlite');
      seedCatalogV1(nonEmptyV1, withSeriesRow: true);
      final dbA = LocalCatalogDatabase(
        NativeDatabase(nonEmptyV1),
        legacyProgressDbPath: () => legacyFile.path,
      );
      addTearDown(dbA.close);
      expect(await dbA.localBookRowById('local:b-v4'), isNull);
      expect(await dbA.select(dbA.localSeriesRows).get(), hasLength(1));

      // Case B: 空 v1 升 v2（模拟 v1 迁移撞锁留空）→ 自动补迁旧库全部数据
      final emptyV1 = File('${tempDir.path}/v1_empty.sqlite');
      seedCatalogV1(emptyV1, withSeriesRow: false);
      final dbB = LocalCatalogDatabase(
        NativeDatabase(emptyV1),
        legacyProgressDbPath: () => legacyFile.path,
      );
      addTearDown(dbB.close);
      expect(await dbB.localBookRowById('local:b-v4'), isNotNull);
      expect(await dbB.mountedRootById('root-v7'), isNotNull);
    });

    test('旧库尚未存在、路径返回 null 或为空白占位文件时绝不提前落标，旧库就绪后自动补迁保留原书 ID', () async {
      final legacyFile = File('${tempDir.path}/delayed_legacy.sqlite');
      final catalogFile = File('${tempDir.path}/delayed_catalog.sqlite');

      // 1) 路径解析暂时返回 null -> 不落完成标记
      final openNull = LocalCatalogDatabase(
        NativeDatabase(catalogFile),
        legacyProgressDbPath: () => null,
      );
      expect(
        await openNull.select(openNull.localCatalogMetaRows).get(),
        isEmpty,
      );
      await openNull.close();

      // 2) 旧库文件尚未懒创建（!existsSync）-> 不落完成标记
      expect(legacyFile.existsSync(), isFalse);
      final openMissing = LocalCatalogDatabase(
        NativeDatabase(catalogFile),
        legacyProgressDbPath: () => legacyFile.path,
      );
      expect(
        await openMissing.select(openMissing.localCatalogMetaRows).get(),
        isEmpty,
      );
      await openMissing.close();

      // 3) 旧库文件刚被创建尚无任何表（0 字节占位）-> 不落完成标记
      legacyFile.createSync();
      final openEmptyFile = LocalCatalogDatabase(
        NativeDatabase(catalogFile),
        legacyProgressDbPath: () => legacyFile.path,
      );
      expect(
        await openEmptyFile.select(openEmptyFile.localCatalogMetaRows).get(),
        isEmpty,
      );
      await openEmptyFile.close();

      // 4) 旧库就绪后再次冷启动 -> 正常迁移全部旧书与挂载根，并原子写入完成标记
      _seedV7(legacyFile);
      final openReady = LocalCatalogDatabase(
        NativeDatabase(catalogFile),
        legacyProgressDbPath: () => legacyFile.path,
      );
      addTearDown(openReady.close);
      expect(await openReady.localBookRowById('local:b-v4'), isNotNull);
      expect(await openReady.mountedRootById('root-v7'), isNotNull);
      final meta = await openReady.select(openReady.localCatalogMetaRows).get();
      expect(
        meta.any(
          (r) => r.key == kLegacyProgressMigratedMetaKey && r.value == '1',
        ),
        isTrue,
      );
    });

    test('Drift schema dump 快照（ProgressDatabase v9 / LocalCatalogDatabase v2 / HttpCacheDatabase v9）与运行时一致', () async {
      void verifySnapshot(
        String path,
        Map<String, Map<String, _ColumnSpec>> actual,
      ) {
        final file = File(path);
        expect(
          file.existsSync(),
          isTrue,
          reason: '缺少 Drift schema 快照：$path，请运行 dart run drift_dev schema dump',
        );
        final json =
            jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
        final entities = (json['entities'] as List<Object?>)
            .cast<Map<String, Object?>>();
        final snapshotTables = <String, Set<String>>{};
        for (final entity in entities) {
          if (entity['type'] != 'table') continue;
          final data = entity['data']! as Map<String, Object?>;
          final name = data['name']! as String;
          final columns = (data['columns']! as List<Object?>)
              .cast<Map<String, Object?>>();
          snapshotTables[name] = <String>{
            for (final c in columns) c['name']! as String,
          };
        }
        expect(
          actual.keys.toSet(),
          snapshotTables.keys.toSet(),
          reason: '$path 表集合与运行时不一致，修改表结构或升级 schemaVersion 后请重新 dump',
        );
        for (final entry in snapshotTables.entries) {
          expect(
            actual[entry.key]!.keys.toSet(),
            entry.value,
            reason: '$path 表 ${entry.key} 列集合与运行时不一致',
          );
        }
      }

      final progressVersionDb = ProgressDatabase(NativeDatabase.memory());
      final progressVersion = progressVersionDb.schemaVersion;
      await progressVersionDb.close();
      verifySnapshot(
        'drift_schemas/progress_database/drift_schema_v$progressVersion.json',
        freshSchema,
      );

      final catalogFile = File('${tempDir.path}/fresh_catalog_v1.sqlite');
      final catalogDb = LocalCatalogDatabase(NativeDatabase(catalogFile));
      final catalogVersion = catalogDb.schemaVersion;
      await catalogDb.allMountedRoots();
      await catalogDb.close();
      verifySnapshot(
        'drift_schemas/local_catalog_database/drift_schema_v$catalogVersion.json',
        _inspectSchema(catalogFile),
      );

      final cacheFile = File('${tempDir.path}/fresh_cache_v8.sqlite');
      final cacheDb = HttpCacheDatabase(NativeDatabase(cacheFile));
      final cacheVersion = cacheDb.schemaVersion;
      await cacheDb.downloadsUsage();
      await cacheDb.close();
      verifySnapshot(
        'drift_schemas/http_cache_database/drift_schema_v$cacheVersion.json',
        _inspectSchema(cacheFile),
      );
    });
  });
}
