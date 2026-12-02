import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' as raw_sqlite;
import 'package:yomu/src/data/cache/http_cache_database.dart';
import 'package:yomu/src/data/local/local_catalog_write_dao.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/sqlite_maintenance.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';

void main() {
  group('SQLite 增量空间回收（auto_vacuum = INCREMENTAL）', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('yomu_sqlite_vacuum_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('HttpCacheDatabase 清空缓存后立即收缩物理文件体积', () async {
      final dbFile = File('${tempDir.path}/cache.sqlite');
      final db = HttpCacheDatabase(NativeDatabase(dbFile));
      addTearDown(db.close);

      // 触发 beforeOpen 并写入 ~2 MB 不可压缩随机感载荷
      final payload = Uint8List.fromList(
        List<int>.generate(256 * 1024, (int i) => (i * 31) & 0xFF),
      );
      for (var i = 0; i < 8; i++) {
        await db.write('https://komga.local', '/pages/$i', 'image', payload);
      }

      final modeRows = await db.customSelect('PRAGMA auto_vacuum').get();
      expect(modeRows.single.data.values.first, kSqliteAutoVacuumIncremental);

      final sizeBeforeClear = await sqliteFilesTotalBytes(dbFile);
      expect(sizeBeforeClear, greaterThan(1500 * 1024));

      await db.clear();
      final sizeAfterClear = await sqliteFilesTotalBytes(dbFile);
      expect(
        sizeAfterClear,
        lessThan(sizeBeforeClear ~/ 4),
        reason: '清空 2 MB 缓存后，增量回收应把空闲页立即还给操作系统',
      );
    });

    test('旧版本 auto_vacuum = 0 的 LocalCatalogDatabase 打开时平滑升级并可回收删除空间', () async {
      final dbFile = File('${tempDir.path}/legacy_progress.sqlite');

      // 1) 用原始 sqlite3 构造一个默认 auto_vacuum = 0 的旧库文件
      final raw = raw_sqlite.sqlite3.open(dbFile.path);
      raw.execute('PRAGMA auto_vacuum = NONE');
      raw.execute('CREATE TABLE legacy_dummy (id INTEGER PRIMARY KEY)');
      raw.execute('INSERT INTO legacy_dummy VALUES (1)');
      raw.dispose();

      // 2) 通过 LocalCatalogDatabase 打开（beforeOpen 自动切到 INCREMENTAL）
      final db = LocalCatalogDatabase(NativeDatabase(dbFile));
      addTearDown(db.close);

      // 插入 2000 行长 entryName 页表制造 ~600 KB 体积
      final longPages = <ArchivePageEntry>[
        for (var i = 1; i <= 2000; i++)
          ArchivePageEntry(
            number: i,
            entryName:
                'content://com.android.externalstorage.documents/tree/SD%3AManga/document/SD%3AManga%2FVeryLongSeriesName%2FVolume_01%2Fpage_${i.toString().padLeft(4, '0')}.jpg',
            uncompressedSize: 409600,
          ),
      ];
      await db.insertImportedLocalBook(
        LocalBookImportDraft(
          bookId: 'local:b_big',
          seriesTitle: 'Big Series',
          bookName: 'Vol 1',
          storageKind: 'ext_folder',
          relativePath: 'Big Series/Vol 1',
          sizeBytes: 1024 * 1024,
          pages: longPages,
        ),
        generateSeriesId: () => 'local:s_big',
      );

      final modeRows = await db.customSelect('PRAGMA auto_vacuum').get();
      expect(modeRows.single.data.values.first, kSqliteAutoVacuumIncremental);

      final sizeWithPages = await sqliteFilesTotalBytes(dbFile);
      expect(sizeWithPages, greaterThan(400 * 1024));

      // 删除全部页行并回收空间
      await db.delete(db.localPagesRows).go();
      final reclaimedPages = await db.reclaimSpace();
      expect(reclaimedPages, greaterThan(50));

      final sizeAfterReclaim = await sqliteFilesTotalBytes(dbFile);
      expect(
        sizeAfterReclaim,
        lessThan(sizeWithPages ~/ 2),
        reason: '删除大量页索引后，reclaimSpace 应切实缩小 SQLite 文件',
      );
    });
  });
}
