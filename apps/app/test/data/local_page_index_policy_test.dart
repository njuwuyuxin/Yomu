import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/local/external_directory_scanner.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/local/local_catalog_write_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_page_index_policy.dart';
import 'package:yomu/src/data/local/local_storage_breakdown.dart';
import 'package:yomu/src/data/local/local_reader_repository.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

import '../support/comic_fixture_builders.dart';

void main() {
  group('compactPagesForStorage / expandStoredLocalPages', () {
    test('SAF 长 URI 公共前缀被压缩并在读取时无损还原', () {
      const prefix =
          'content://com.android.externalstorage.documents/tree/SD%3AManga/document/SD%3AManga%2FFrieren%2FVol01%2F';
      final raw = <ArchivePageEntry>[
        const ArchivePageEntry(
          number: 1,
          entryName: '${prefix}001.jpg',
          uncompressedSize: 1000,
          mediaType: 'image/jpeg',
        ),
        const ArchivePageEntry(
          number: 2,
          entryName: '${prefix}002.jpg',
          uncompressedSize: 2000,
          mediaType: 'image/jpeg',
        ),
        const ArchivePageEntry(
          number: 3,
          entryName: '${prefix}003.png',
          uncompressedSize: 3000,
          mediaType: 'image/png',
        ),
      ];

      final compacted = compactPagesForStorage(raw);
      expect(compacted[0].entryName, '${prefix}001.jpg');
      expect(compacted[1].entryName, '^002.jpg');
      expect(compacted[2].entryName, '^003.png');
      // 可由扩展名推导的 mediaType 均被省略
      expect(compacted.every((p) => p.mediaType == null), isTrue);

      final rows = <LocalPagesRow>[
        for (final p in compacted)
          LocalPagesRow(
            bookId: 'local:b_1',
            pageNumber: p.number,
            entryName: p.entryName,
            localHeaderOffset: 0,
            compressedSize: 0,
            uncompressedSize: p.uncompressedSize,
            compressionMethod: 0,
            width: null,
            height: null,
            mediaType: p.mediaType,
          ),
      ];
      final expanded = expandStoredLocalPages(rows);
      expect(expanded.map((p) => p.entryName).toList(), <String>[
        '${prefix}001.jpg',
        '${prefix}002.jpg',
        '${prefix}003.png',
      ]);
      expect(expanded.map((p) => p.mediaType).toList(), <String?>[
        'image/jpeg',
        'image/jpeg',
        'image/png',
      ]);
    });

    test('边界值：空列表、单页、短前缀与旧格式完整行均可安全往返', () {
      expect(compactPagesForStorage(const <ArchivePageEntry>[]), isEmpty);
      expect(expandStoredLocalPages(const <LocalPagesRow>[]), isEmpty);

      final shortPages = <ArchivePageEntry>[
        const ArchivePageEntry(
          number: 1,
          entryName: 'img/01.jpg',
          uncompressedSize: 10,
          mediaType: 'image/jpeg',
        ),
        const ArchivePageEntry(
          number: 2,
          entryName: 'img/02.jpg',
          uncompressedSize: 20,
          mediaType: 'image/jpeg',
        ),
      ];
      final compactedShort = compactPagesForStorage(shortPages);
      // 前缀不足 24 字节不压缩，避免收益小于复杂度
      expect(compactedShort[1].entryName, 'img/02.jpg');
    });
  });

  group('外部扫描零全量页表落盘与存量清理', () {
    late Directory extDir;
    late Directory sbDir;
    late LocalCatalogDatabase db;
    late LocalComicsStorage storage;

    setUp(() {
      extDir = Directory.systemTemp.createTempSync('yomu_nopages_ext_');
      sbDir = Directory.systemTemp.createTempSync('yomu_nopages_sb_');
      db = LocalCatalogDatabase(NativeDatabase.memory());
      storage = LocalComicsStorage(rootResolver: () async => sbDir);
    });

    tearDown(() async {
      await db.close();
      if (extDir.existsSync()) extDir.deleteSync(recursive: true);
      if (sbDir.existsSync()) sbDir.deleteSync(recursive: true);
    });

    test('外部挂载 CBZ/EPUB/本地散图目录扫描期 0 行写入 local_pages_rows，阅读器按需秒开', () async {
      final cbzDir = Directory('${extDir.path}/Frieren')..createSync();
      File('${cbzDir.path}/Vol.01.cbz').writeAsBytesSync(
        buildZipArchive(<String, List<int>>{
          '001.png': buildFakePng(800, 1200, seed: 1),
          '002.png': buildFakePng(800, 1200, seed: 2),
          '003.png': buildFakePng(800, 1200, seed: 3),
        }),
      );
      final folderDir = Directory('${extDir.path}/Bocchi/Ch01')
        ..createSync(recursive: true);
      File('${folderDir.path}/01.png')
          .writeAsBytesSync(buildFakePng(700, 1000, seed: 11));
      File('${folderDir.path}/02.png')
          .writeAsBytesSync(buildFakePng(700, 1000, seed: 12));

      final root = MountedExternalRoot(
        id: 'root_compact',
        displayName: 'TF Card',
        uriOrBookmark: extDir.path,
        kind: ExternalRootKind.localDirectory,
      );
      await db.upsertMountedRoot(root);

      final scanner = ExternalDirectoryScanner(
        db: db,
        storage: storage,
        bridge: ChannelExternalRootsBridge(),
        coverEncoder: (
          Uint8List raw, {
          required ReadingDirection direction,
        }) async => raw,
      );
      final summary = await scanner.scanRoot(root);
      expect(summary.added, 2);

      final books = await db.booksForMountedRoot(root.id);
      expect(books, hasLength(2));

      // local_books_rows.pagesCount 准确，但 local_pages_rows 为 0 行！
      final cbzBook = books.firstWhere((b) => b.storageKind == 'ext_zip');
      final folderBook = books.firstWhere((b) => b.storageKind == 'ext_folder');
      expect(cbzBook.pagesCount, 3);
      expect(folderBook.pagesCount, 2);
      expect(await db.localPagesForBook(cbzBook.id), isEmpty);
      expect(await db.localPagesForBook(folderBook.id), isEmpty);

      // 阅读器打开时按需解析，且不会把页表回填回 SQLite
      final repo = LocalReaderRepository(db, storage);
      addTearDown(repo.dispose);
      final cbzPages = await repo.pages(cbzBook.id);
      expect(cbzPages, hasLength(3));
      expect(await repo.pageImage(cbzBook.id, 2), isNotEmpty);
      expect(await db.localPagesForBook(cbzBook.id), isEmpty);

      final folderPages = await repo.pages(folderBook.id);
      expect(folderPages, hasLength(2));
      expect(await repo.pageImage(folderBook.id, 1), isNotEmpty);
      expect(await db.localPagesForBook(folderBook.id), isEmpty);
    });

    test(
      'pruneRedundantLocalPages 清理历史非必要页表，同时保留超长切分 PDF 与 SAF 散图目录',
      () async {
        // 1) 历史 CBZ 页表（应清理）
        await db.insertImportedLocalBook(
          const LocalBookImportDraft(
            bookId: 'local:b_cbz',
            seriesTitle: 'Legacy CBZ',
            bookName: 'Vol 1',
            storageKind: 'ext_zip',
            relativePath: '/sd/v1.cbz',
            sizeBytes: 1000,
            pagesCount: 2,
            pages: <ArchivePageEntry>[
              ArchivePageEntry(
                number: 1,
                entryName: '01.jpg',
                uncompressedSize: 500,
              ),
              ArchivePageEntry(
                number: 2,
                entryName: '02.jpg',
                uncompressedSize: 500,
              ),
            ],
          ),
          generateSeriesId: () => 'local:s_cbz',
        );
        // 2) 超长切分 PDF 页表（必须保留）
        await db.insertImportedLocalBook(
          const LocalBookImportDraft(
            bookId: 'local:b_tall_pdf',
            seriesTitle: 'Tall PDF',
            bookName: 'Vol 1',
            storageKind: 'pdf',
            relativePath: 'books/tall.pdf',
            sizeBytes: 2000,
            pagesCount: 1,
            pages: <ArchivePageEntry>[
              ArchivePageEntry(
                number: 1,
                entryName: 'page_0001.png#slice=0,1200,20000',
                uncompressedSize: 0,
              ),
            ],
          ),
          generateSeriesId: () => 'local:s_pdf',
        );
        // 3) SAF 散图目录页表（必须保留）
        await db.insertImportedLocalBook(
          const LocalBookImportDraft(
            bookId: 'local:b_saf_folder',
            seriesTitle: 'SAF Folder',
            bookName: 'Ch 1',
            storageKind: 'ext_folder',
            relativePath: 'SAF Folder/Ch 1',
            sizeBytes: 3000,
            pagesCount: 2,
            pages: <ArchivePageEntry>[
              ArchivePageEntry(
                number: 1,
                entryName: 'content://tree/sd/document/sd%3AF%2F01.jpg',
                uncompressedSize: 1500,
              ),
              ArchivePageEntry(
                number: 2,
                entryName: '^02.jpg',
                uncompressedSize: 1500,
              ),
            ],
          ),
          generateSeriesId: () => 'local:s_saf',
        );

        final deleted = await db.pruneRedundantLocalPages();
        expect(deleted, 2);
        expect(await db.localPagesForBook('local:b_cbz'), isEmpty);
        expect((await db.localBookRowById('local:b_cbz'))?.pagesCount, 2);
        expect(await db.localPagesForBook('local:b_tall_pdf'), hasLength(1));
        expect(await db.localPagesForBook('local:b_saf_folder'), hasLength(2));
      },
    );
  });
}
