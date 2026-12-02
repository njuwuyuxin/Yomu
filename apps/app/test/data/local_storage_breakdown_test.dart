import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/l10n/l10n.dart';
import 'package:yomu/src/data/cache/http_cache_database.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/local/local_catalog_write_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/remote_mount/remote_staging_cache.dart';
import 'package:yomu/src/providers/cache_providers.dart';
import 'package:yomu/src/providers/local_storage_provider.dart';
import 'package:yomu/src/providers/progress_providers.dart';
import 'package:yomu/src/widgets/local_storage_section.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';

void main() {
  group('LocalStorageInspector 与存储统计校准', () {
    late Directory tempDir;
    late File dbFile;
    late LocalCatalogDatabase db;
    late LocalComicsStorage storage;
    late RemoteStagingCache stagingCache;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('yomu_storage_split_');
      dbFile = File('${tempDir.path}/komga_native.sqlite');
      db = LocalCatalogDatabase(NativeDatabase(dbFile));
      storage = LocalComicsStorage(
        rootResolver: () async => Directory('${tempDir.path}/local_comics'),
      );
      stagingCache = RemoteStagingCache(
        directoryResolver: () async {
          final dir = Directory('${tempDir.path}/remote_staging');
          if (!await dir.exists()) await dir.create(recursive: true);
          return dir;
        },
      );
    });

    tearDown(() async {
      await db.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('formatStorageBytes 支持 B / KB / MB / GB', () {
      expect(formatStorageBytes(0), '0 B');
      expect(formatStorageBytes(512), '512 B');
      expect(formatStorageBytes(2048), '2 KB');
      expect(formatStorageBytes(15 * 1024 * 1024), '15.0 MB');
      expect(formatStorageBytes(2 * 1024 * 1024 * 1024), '2.00 GB');
    });

    test('localStorageUsage 仅计受管沙盒书，不把外部原位挂载书误算入机内存储', () async {
      final managedImported = await db.insertImportedLocalBook(
        const LocalBookImportDraft(
          bookId: 'book_managed',
          seriesTitle: 'Managed Series',
          bookName: 'Vol 1',
          number: '1',
          numberSort: 1,
          storageKind: 'cbz',
          relativePath: 'archives/book_managed.cbz',
          sizeBytes: 12 * 1024 * 1024,
          pagesCount: 20,
          pages: <ArchivePageEntry>[],
        ),
        generateSeriesId: () => 'ser_managed',
      );
      await db.insertImportedLocalBook(
        const LocalBookImportDraft(
          bookId: 'book_external',
          seriesTitle: 'SD Card Series',
          bookName: 'SD Vol 1',
          number: '1',
          numberSort: 1,
          storageKind: 'ext_zip',
          relativePath: 'content://tree/sd/vol1.cbz',
          mountRootId: 'root_sd',
          sourceRelativePath: 'vol1.cbz',
          sizeBytes: 200 * 1024 * 1024 * 1024,
          pagesCount: 100,
          pages: <ArchivePageEntry>[],
        ),
        generateSeriesId: () => 'ser_external',
      );

      final legacyUsage = await db.localStorageUsage();
      expect(legacyUsage.booksCount, 1);
      expect(legacyUsage.totalBytes, 12 * 1024 * 1024);

      final root = await storage.rootDirectory();
      final coversDir = Directory('${root.path}/covers');
      await coversDir.create(recursive: true);
      final thumbFile = File('${coversDir.path}/book_external.webp');
      await thumbFile.writeAsBytes(List<int>.filled(4096, 1));
      final customCover = File('${coversDir.path}/series_custom.webp');
      await customCover.writeAsBytes(List<int>.filled(8192, 2));

      await (db.update(
        db.localSeriesRows,
      )..where((t) => t.id.equals(managedImported.seriesId))).write(
        const LocalSeriesRowsCompanion(
          customCoverPath: Value<String?>('covers/series_custom.webp'),
        ),
      );
      await (db.update(
        db.localBooksRows,
      )..where((t) => t.id.equals('book_external'))).write(
        const LocalBooksRowsCompanion(
          coverThumbPath: Value<String?>('covers/book_external.webp'),
        ),
      );

      final stagingDir = Directory('${tempDir.path}/remote_staging');
      await stagingDir.create(recursive: true);
      await File('${stagingDir.path}/staged.pdf')
          .writeAsBytes(List<int>.filled(10240, 3));

      final inspector = LocalStorageInspector(
        db: db,
        storage: storage,
        stagingCache: stagingCache,
        progressDbFileResolver: () async => dbFile,
      );

      final breakdown = await inspector.inspect();
      expect(breakdown.managedBooksCount, 1);
      expect(breakdown.managedBooksBytes, 12 * 1024 * 1024);
      expect(breakdown.externalBooksCount, 1);
      expect(breakdown.externalBooksBytes, 200 * 1024 * 1024 * 1024);
      expect(breakdown.coverThumbsCount, 2);
      expect(breakdown.coverThumbsBytes, 4096 + 8192);
      expect(breakdown.databaseBytes, greaterThan(0));
      expect(breakdown.stagingFilesCount, 1);
      expect(breakdown.stagingBytes, 10240);
      expect(
        breakdown.internalTotalBytes,
        breakdown.managedBooksBytes +
            breakdown.coverThumbsBytes +
            breakdown.databaseBytes,
      );

      // 清理封面缩略图：删掉自动生成缩略图，严格保留系列自定义封面。
      final cleaned = await inspector.clearCoverThumbnails();
      expect(cleaned.removedFiles, 1);
      expect(cleaned.reclaimedBytes, 4096);
      expect(await thumbFile.exists(), isFalse);
      expect(await customCover.exists(), isTrue);

      final bookAfter = await db.localBookRowById('book_external');
      expect(bookAfter?.coverThumbPath, isNull);

      // 清空远程暂存区。
      final stagingBefore = await stagingCache.inspectUsage();
      expect(stagingBefore.fileCount, 1);
      expect(stagingBefore.totalBytes, 10240);
      expect(await stagingCache.clearAll(), 1);
      final stagingAfter = await stagingCache.inspectUsage();
      expect(stagingAfter.fileCount, 0);
      expect(stagingAfter.totalBytes, 0);
    });

    test('compactDatabases 清理历史冗余页表并回收 SQLite 空闲页', () async {
      await db.insertImportedLocalBook(
        LocalBookImportDraft(
          bookId: 'book_old',
          seriesTitle: 'Legacy',
          bookName: 'Legacy Vol 1',
          number: '1',
          numberSort: 1,
          storageKind: 'ext_zip',
          relativePath: '/sd/legacy.cbz',
          mountRootId: 'root_sd',
          sourceRelativePath: 'legacy.cbz',
          sizeBytes: 1024,
          pages: <ArchivePageEntry>[
            for (var i = 1; i <= 400; i++)
              ArchivePageEntry(
                number: i,
                entryName: 'chapter_01/very_long_page_name_${'x' * 80}_$i.jpg',
                uncompressedSize: 1024,
              ),
          ],
        ),
        generateSeriesId: () => 'ser_old',
      );

      final inspector = LocalStorageInspector(
        db: db,
        storage: storage,
        progressDbFileResolver: () async => dbFile,
      );
      final compactResult = await inspector.compactDatabases();
      expect(compactResult.prunedPageRows, 400);
      expect(await db.localPagesForBook('book_old'), isEmpty);
      // 册页数仍保留，阅读器打开时按需解析。
      final book = await db.localBookById('book_old');
      expect(book?.pagesCount, 400);
    });
  });

  group('LocalStorageSection Widget 交互', () {
    testWidgets('展示拆分项并支持确认清理封面缩略图与整理数据库', (WidgetTester tester) async {
      final db = LocalCatalogDatabase(NativeDatabase.memory());
      final cacheDb = HttpCacheDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      addTearDown(cacheDb.close);

      final fakeInspector = _FakeLocalStorageInspector(
        const LocalStorageBreakdown(
          managedBooksCount: 3,
          managedBooksBytes: 120 * 1024 * 1024,
          externalBooksCount: 40,
          externalBooksBytes: 18 * 1024 * 1024 * 1024,
          coverThumbsCount: 5,
          coverThumbsBytes: 320 * 1024,
          databaseBytes: 2 * 1024 * 1024,
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            localCatalogDatabaseProvider.overrideWithValue(db),
            httpCacheDatabaseProvider.overrideWithValue(cacheDb),
            localStorageInspectorProvider.overrideWithValue(fakeInspector),
          ],
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.light(),
            home: const Scaffold(
              body: SingleChildScrollView(child: LocalStorageSection()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('local-center-storage-managed')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('local-center-storage-external')),
        findsOneWidget,
      );
      expect(find.textContaining('read in place'), findsOneWidget);
      expect(find.textContaining('5 images'), findsOneWidget);

      // 点击清理封面并确认。
      await tester.tap(find.byKey(const Key('local-center-clear-covers')));
      await tester.pumpAndSettle();
      expect(find.text('Clear cover thumbnails?'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Clear'));
      await tester.pumpAndSettle();
      expect(fakeInspector.clearCalls, 1);
      expect(find.text('No cached cover thumbnails'), findsOneWidget);

      // 点击整理数据库空间。
      await tester.tap(find.byKey(const Key('local-center-compact-db')));
      await tester.pumpAndSettle();
      expect(fakeInspector.compactCalls, 1);
      expect(find.textContaining('Database optimized'), findsOneWidget);
    });
  });
}

class _FakeLocalStorageInspector implements LocalStorageInspector {
  _FakeLocalStorageInspector(this._state);

  LocalStorageBreakdown _state;
  int clearCalls = 0;
  int compactCalls = 0;

  @override
  Stream<void> watchCatalogUpdates() => const Stream<void>.empty();

  @override
  Future<LocalStorageBreakdown> inspect() async => _state;

  @override
  Future<CoverCleanupResult> clearCoverThumbnails() async {
    clearCalls++;
    final removed = _state.coverThumbsCount;
    final bytes = _state.coverThumbsBytes;
    _state = LocalStorageBreakdown(
      managedBooksCount: _state.managedBooksCount,
      managedBooksBytes: _state.managedBooksBytes,
      externalBooksCount: _state.externalBooksCount,
      externalBooksBytes: _state.externalBooksBytes,
      coverThumbsCount: 0,
      coverThumbsBytes: 0,
      databaseBytes: _state.databaseBytes,
    );
    return CoverCleanupResult(removedFiles: removed, reclaimedBytes: bytes);
  }

  @override
  Future<DatabaseCompactResult> compactDatabases({
    HttpCacheDatabase? cacheDb,
  }) async {
    compactCalls++;
    return const DatabaseCompactResult(
      prunedPageRows: 240,
      reclaimedBytes: 512 * 1024,
    );
  }
}
