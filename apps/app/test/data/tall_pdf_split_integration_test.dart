import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/local/comic_file_picker.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/local/local_catalog_write_dao.dart';
import 'package:yomu/src/data/local/local_comic_importer.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_reader_repository.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu/src/data/reader_prefs.dart';
import 'package:yomu/src/features/reader/reader_navigation_state.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';
import 'package:yomu_reader/yomu_reader.dart';

typedef _RenderCall = ({
  int pageNumber,
  int targetWidthPx,
  double? clipTop,
  double? clipBottom,
});

final class _TallFakePdfBridge implements NativePdfBridge {
  final List<_RenderCall> renderCalls = <_RenderCall>[];
  int inspectCalls = 0;

  @override
  Future<PdfDocumentInfo> inspect(String filePath, {String? password}) async {
    inspectCalls++;
    return const PdfDocumentInfo(
      pageCount: 2,
      title: '野兽都该死 外传特刊 #1',
      pages: <PdfPageMetrics>[
        PdfPageMetrics(
          pageNumber: 1,
          widthPt: 720,
          heightPt: 20549,
          gutterBands: <({int startPt, int endPt})>[
            (startPt: 1200, endPt: 1320),
            (startPt: 2420, endPt: 2540),
          ],
        ),
        PdfPageMetrics(pageNumber: 2, widthPt: 720, heightPt: 15311),
      ],
      outline: <PdfOutlineItem>[
        PdfOutlineItem(title: 'Part 1', startPage: 1),
        PdfOutlineItem(title: 'Part 2', startPage: 2),
      ],
    );
  }

  @override
  Future<Uint8List> renderPage({
    required String filePath,
    required int pageNumber,
    required int targetWidthPx,
    double? clipTopFraction,
    double? clipBottomFraction,
    String? password,
  }) async {
    renderCalls.add((
      pageNumber: pageNumber,
      targetWidthPx: targetWidthPx,
      clipTop: clipTopFraction,
      clipBottom: clipBottomFraction,
    ));
    return Uint8List.fromList(<int>[
      0x89,
      0x50,
      0x4E,
      0x47,
      pageNumber,
      ((clipTopFraction ?? 0) * 100).round(),
    ]);
  }

  @override
  Future<void> closeDocument(String filePath) async {}
}

void main() {
  group('超长单页 PDF 智能虚拟分页、存量升级与自动条漫模式', () {
    test('新导入超长 PDF 自动按留白虚拟分页、重映射大纲、按区域高清渲染并将系列设为 webtoon', () async {
      final srcTemp = Directory.systemTemp.createTempSync('yomu_tall_pdf_src_');
      final sbTemp = Directory.systemTemp.createTempSync('yomu_tall_pdf_sb_');
      final db = LocalCatalogDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await db.close();
        if (srcTemp.existsSync()) srcTemp.deleteSync(recursive: true);
        if (sbTemp.existsSync()) sbTemp.deleteSync(recursive: true);
      });

      final bridge = _TallFakePdfBridge();
      final storage = LocalComicsStorage(rootResolver: () async => sbTemp);
      final importer = LocalComicImporter(
        db: db,
        storage: storage,
        pdfBridge: bridge,
        coverEncoder: (
          Uint8List raw, {
          required ReadingDirection direction,
        }) async => raw,
      );

      final pdfFile = File('${srcTemp.path}/Special 01.pdf')
        ..writeAsBytesSync(utf8.encode('%PDF-1.7\n%%EOF\n'));
      final result = await importer.importArchiveFiles(<PickedComicFile>[
        PickedComicFile.fromFile(pdfFile, name: 'Special 01.pdf'),
      ]);
      expect(result.importedCount, 1);

      final bookId = result.importedBookIds.single;
      final series = (await db.queryLocalSeries()).items.single;
      expect(series.readingDirection, ReadingDirection.webtoon);

      // 封面应使用第 1 片而非整张超长页
      expect(bridge.renderCalls, hasLength(1));
      expect(bridge.renderCalls.single.pageNumber, 1);
      expect(bridge.renderCalls.single.clipTop, 0.0);
      expect(bridge.renderCalls.single.clipBottom, lessThan(0.15));

      final indexed = await db.localPagesForBook(bookId);
      expect(indexed.length, greaterThan(25));
      // 第 1 片应落刀在留白带 (1200..1320) 中心 1260pt，即 height = 1260 * 2 = 2520
      expect(indexed.first.entryName, 'page_0001.png#slice=0,1260,20549');
      expect(indexed.first.height, 2520);

      // 物理第 2 页的大纲起始页被准确重映射到对应虚拟页
      final chapters = await db.bookChapters(bookId);
      final firstP2Idx = indexed.indexWhere(
        (r) => r.entryName.startsWith('page_0002.png#slice='),
      );
      expect(firstP2Idx, greaterThan(10));
      expect(chapters, <BookChapter>[
        const BookChapter(title: 'Part 1', startPage: 1),
        BookChapter(title: 'Part 2', startPage: firstP2Idx + 1),
      ]);

      // 通过仓库读取虚拟页时零次二次 inspect，且精确传递物理页号与归一化裁剪区间
      final repo = LocalReaderRepository(db, storage, pdfBridge: bridge);
      addTearDown(repo.dispose);
      bridge.inspectCalls = 0;
      bridge.renderCalls.clear();

      final pages = await repo.pages(bookId);
      expect(pages.length, indexed.length);
      expect(pages.every((p) => p.fromTallStrip), isTrue);
      expect(bridge.inspectCalls, 0);

      await repo.pageImage(bookId, firstP2Idx + 1);
      expect(bridge.renderCalls.single.pageNumber, 2);
      expect(bridge.renderCalls.single.clipTop, 0.0);
      expect(bridge.renderCalls.single.clipBottom, lessThan(0.2));
    });

    test('已入库的旧 2 页超长 PDF 打开时静默升级页表、重映射旧进度、更新封面并设为 webtoon', () async {
      final sbTemp = Directory.systemTemp.createTempSync('yomu_tall_up_sb_');
      final db = LocalCatalogDatabase(NativeDatabase.memory());
      final progressDb = ProgressDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await db.close();
        await progressDb.close();
        if (sbTemp.existsSync()) sbTemp.deleteSync(recursive: true);
      });

      final storage = LocalComicsStorage(rootResolver: () async => sbTemp);
      final pdfFile = await storage.resolveFile('books/legacy.pdf');
      await pdfFile.parent.create(recursive: true);
      await pdfFile.writeAsBytes(utf8.encode('%PDF-1.7\n%%EOF\n'));
      final oldCover = await storage.resolveFile('covers/legacy.png');
      await oldCover.parent.create(recursive: true);
      await oldCover.writeAsBytes(const <int>[1, 2, 3]);

      const bookId = 'local:book:legacy-tall';
      await db.insertImportedLocalBook(
        const LocalBookImportDraft(
          bookId: bookId,
          seriesTitle: '野兽都该死 外传特刊',
          bookName: '特刊 01:6491',
          storageKind: 'pdf',
          relativePath: 'books/legacy.pdf',
          sizeBytes: 128,
          coverThumbPath: 'covers/legacy.png',
          readingDirection: ReadingDirection.unknown,
          pages: <ArchivePageEntry>[
            ArchivePageEntry(
              number: 1,
              entryName: 'page_0001.png',
              uncompressedSize: 0,
              width: 1440,
              height: 41098,
              mediaType: 'image/png',
            ),
            ArchivePageEntry(
              number: 2,
              entryName: 'page_0002.png',
              uncompressedSize: 0,
              width: 1440,
              height: 30622,
              mediaType: 'image/png',
            ),
          ],
        ),
        generateSeriesId: () => 'local:series:legacy-tall',
      );
      // 模拟用户此前读到旧物理第 2 页（未读完）
      await progressDb
          .into(progressDb.localProgress)
          .insert(
            LocalProgressCompanion.insert(
              scope: const Value<String>(kLocalSourceKey),
              bookId: bookId,
              page: 2,
              completed: false,
              updatedAt: DateTime.utc(2026, 12, 1),
            ),
          );

      final bridge = _TallFakePdfBridge();
      final repo = LocalReaderRepository(
        db,
        storage,
        progressDb: progressDb,
        pdfBridge: bridge,
      );
      addTearDown(repo.dispose);

      final pages = await repo.pages(bookId);
      expect(pages.length, greaterThan(25));
      expect(pages.every((p) => p.fromTallStrip), isTrue);

      // 数据库总页数、系列方向、旧进度与封面缩略图均已同步升级
      final updatedBook = await db.localBookById(bookId);
      expect(updatedBook!.pagesCount, pages.length);
      final updatedSeries = await db.localSeriesById(
        'local:series:legacy-tall',
      );
      expect(updatedSeries!.readingDirection, ReadingDirection.webtoon);

      final rows = await db.localPagesForBook(bookId);
      final firstP2Idx = rows.indexWhere(
        (r) => r.entryName.startsWith('page_0002.png#slice='),
      );
      final updatedProgress = await progressDb.record(
        bookId,
        scope: kLocalSourceKey,
      );
      expect(updatedProgress!.page, firstP2Idx + 1);

      // 再次打开不再触发 inspect
      bridge.inspectCalls = 0;
      final second = await repo.pages(bookId);
      expect(second.length, pages.length);
      expect(bridge.inspectCalls, 0);
    });

    test('跟随书籍（auto）对超长条漫页默认启用纵向滚动，手动选择单页/双页仍可覆盖', () {
      final nav = ReaderNavigationState();
      final tallPages = <PageInfo>[
        const PageInfo(
          number: 1,
          width: 1440,
          height: 2520,
          fromTallStrip: true,
        ),
        const PageInfo(
          number: 2,
          width: 1440,
          height: 2480,
          fromTallStrip: true,
        ),
      ];
      final autoLayout = nav.buildLayout(
        pages: tallPages,
        tabletLayout: TabletLayoutChoice.auto,
        config: const ReaderConfig(mode: ReaderModeChoice.auto),
        resumedPage: 1,
        groupFrom: null,
        direction: ReadingDirection.unknown,
      );
      expect(autoLayout.mode, ReadingMode.verticalScroll);

      // 用户显式切到单页或双页，尊重用户选择
      final singleLayout = nav.buildLayout(
        pages: tallPages,
        tabletLayout: TabletLayoutChoice.auto,
        config: const ReaderConfig(mode: ReaderModeChoice.single),
        resumedPage: 1,
        groupFrom: null,
        direction: ReadingDirection.unknown,
      );
      expect(singleLayout.mode, ReadingMode.paged);

      final doubleLayout = nav.buildLayout(
        pages: tallPages,
        tabletLayout: TabletLayoutChoice.auto,
        config: const ReaderConfig(mode: ReaderModeChoice.double),
        resumedPage: 1,
        groupFrom: null,
        direction: ReadingDirection.unknown,
      );
      expect(doubleLayout.mode, ReadingMode.doublePage);
    });

    test('横屏自动双页：横屏双页、回竖屏回到原来的模式（条漫始终纵向）', () {
      final nav = ReaderNavigationState();
      final pages = <PageInfo>[
        const PageInfo(
          number: 1,
          mediaType: 'image/png',
          width: 800,
          height: 1200,
        ),
        const PageInfo(
          number: 2,
          mediaType: 'image/png',
          width: 800,
          height: 1200,
        ),
        const PageInfo(
          number: 3,
          mediaType: 'image/png',
          width: 800,
          height: 1200,
        ),
      ];

      ReadingMode modeAt({
        required bool landscape,
        ReaderModeChoice choice = ReaderModeChoice.auto,
        ReadingDirection direction = ReadingDirection.leftToRight,
        bool landscapeAutoDoublePage = true,
      }) => nav
          .buildLayout(
            pages: pages,
            tabletLayout: TabletLayoutChoice.auto,
            config: ReaderConfig(mode: choice),
            resumedPage: 1,
            groupFrom: null,
            direction: direction,
            landscape: landscape,
            tablet: false,
            landscapeAutoDoublePage: landscapeAutoDoublePage,
          )
          .mode;

      // 竖屏单页 → 横屏双页 → 回竖屏单页。
      expect(modeAt(landscape: false), ReadingMode.paged);
      expect(modeAt(landscape: true), ReadingMode.doublePage);
      expect(modeAt(landscape: false), ReadingMode.paged);

      // 竖屏就是双页 → 全程双页。
      expect(
        modeAt(landscape: false, choice: ReaderModeChoice.double),
        ReadingMode.doublePage,
      );
      expect(
        modeAt(landscape: true, choice: ReaderModeChoice.double),
        ReadingMode.doublePage,
      );

      // 条漫在横屏也不被掰成双页。
      expect(
        modeAt(landscape: true, direction: ReadingDirection.webtoon),
        ReadingMode.verticalScroll,
      );

      // 关掉开关：横屏保持竖屏模式。
      expect(
        modeAt(landscape: true, landscapeAutoDoublePage: false),
        ReadingMode.paged,
      );
    });
  });
}
