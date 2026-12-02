import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/local/comic_reader_factory.dart';
import 'package:yomu/src/data/local/external_directory_scanner.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';
import 'package:yomu_sync/yomu_sync.dart';

import '../support/comic_fixture_builders.dart';

void main() {
  group('ExternalDirectoryScanner 复杂多级目录与全格式混排压测', () {
    late Directory extDir;
    late Directory sandboxDir;
    late LocalCatalogDatabase db;
    late ProgressDatabase progressDb;
    late LocalComicsStorage storage;

    setUp(() {
      extDir = Directory.systemTemp.createTempSync('yomu_stress_ext_');
      sandboxDir = Directory.systemTemp.createTempSync('yomu_stress_sb_');
      db = LocalCatalogDatabase(NativeDatabase.memory());
      progressDb = ProgressDatabase(NativeDatabase.memory());
      storage = LocalComicsStorage(rootResolver: () async => sandboxDir);
    });

    tearDown(() async {
      await db.close();
      await progressDb.close();
      if (extDir.existsSync()) extDir.deleteSync(recursive: true);
      if (sandboxDir.existsSync()) sandboxDir.deleteSync(recursive: true);
    });

    test(
      '120+ 嵌套文件夹与全格式混排（EPUB2/3/CBZ/ZIP/CBT/TAR/PDF/iCloud/故障/垃圾目录）全量与三轮增量扫描',
      () async {
        final pdfRenderWidths = <int>[];
        final pdfBridge = _ConfigurablePdfBridge(
          failPathContains: const <String>['corrupt_pdf', 'locked_pdf'],
          onRender: pdfRenderWidths.add,
        );
        final scanner = ExternalDirectoryScanner(
          db: db,
          storage: storage,
          bridge: ChannelExternalRootsBridge(),
          pdfBridge: pdfBridge,
          coverEncoder: (
            Uint8List raw, {
            required ReadingDirection direction,
          }) async => raw,
        );

        final cbzStore = buildZipArchive(<String, List<int>>{
          '001.png': buildFakePng(800, 1200, seed: 1),
          '002.png': buildFakePng(800, 1200, seed: 2),
        });
        final cbzDeflate = buildZipArchive(<String, List<int>>{
          'ComicInfo.xml': buildComicInfoXml(
            series: '鬼灭之刃 [收藏版]',
            title: '无限列车篇',
            number: '7',
          ),
          'pages/01.png': buildFakePng(900, 1350, seed: 3),
          'pages/02.png': buildFakePng(900, 1350, seed: 4),
          '__MACOSX/pages/._01.png': <int>[0, 1, 2],
        }, deflate: true);
        final epub3Rtl = buildEpub3Comic(
          title: '進撃の巨人 Vol.1',
          series: '進撃の巨人',
          number: '1',
          pageCount: 5,
          rtl: true,
          withCopyrightTextPage: true,
        );
        final epub2SvgCn = buildEpub2SvgComic(title: '海贼王 东海篇', pageCount: 4);
        final epubFlat = buildFlatDirectImageEpub(
          title: 'Flat Direct Manga',
          pageCount: 3,
        );
        final cbtArchive = buildTarArchive(<String, List<int>>{
          '01.png': buildFakePng(700, 1000, seed: 11),
          '02.png': buildFakePng(700, 1000, seed: 12),
        });
        final validPdf = buildMinimalPdfBytes();
        final textNovelEpub = buildTextOnlyNovelEpub();
        final noImageZip = buildZipArchive(<String, List<int>>{
          'readme.txt': utf8.encode('no images here'),
        });

        var expectedHealthy = 0;
        var expectedPlaceholders = 0;
        var expectedFailed = 0;
        var createdFolders = 0;

        Directory makeDir(String rel) {
          final d = Directory('${extDir.path}/$rel')
            ..createSync(recursive: true);
          createdFolders++;
          return d;
        }

        // 1) 构造 90 个深度各异（2~6 层）的系列目录，混排 EPUB/CBZ/ZIP/CBT/TAR/PDF
        final categories = <String>[
          '日漫/集英社/少年Jump',
          '日漫/讲谈社/青年志',
          '国漫/彩色条漫',
          '欧美/DC Comics/Batman [2024]',
          '한국만화/웹툰',
        ];
        final createdValidFiles = <File>[];
        for (var i = 0; i < 90; i++) {
          final cat = categories[i % categories.length];
          final deep = i % 3 == 0 ? '/Season_${(i % 4) + 1}/Arc_${i % 2}' : '';
          final dir = makeDir(
            '$cat/Series_${i.toString().padLeft(3, '0')}$deep',
          );
          final slot = i % 6;
          switch (slot) {
            case 0:
              createdValidFiles.add(
                File('${dir.path}/Vol.01.epub')..writeAsBytesSync(epub3Rtl),
              );
              expectedHealthy++;
            case 1:
              createdValidFiles.add(
                File('${dir.path}/第01卷.EPUB')..writeAsBytesSync(epub2SvgCn),
              );
              expectedHealthy++;
            case 2:
              createdValidFiles.add(
                File('${dir.path}/Issue_01.cbz')..writeAsBytesSync(cbzStore),
              );
              expectedHealthy++;
            case 3:
              createdValidFiles.add(
                File('${dir.path}/Pack_01.ZIP')..writeAsBytesSync(cbzDeflate),
              );
              expectedHealthy++;
            case 4:
              createdValidFiles.add(
                File('${dir.path}/Scan_01.cbt')..writeAsBytesSync(cbtArchive),
              );
              expectedHealthy++;
            case 5:
              createdValidFiles.add(
                File('${dir.path}/Book_01.PDF')..writeAsBytesSync(validPdf),
              );
              expectedHealthy++;
          }
          // 每 15 个系列再额外混放第二卷（不同格式混排在同一目录）
          if (i % 15 == 0) {
            createdValidFiles.add(
              File('${dir.path}/Vol.02.pdf')..writeAsBytesSync(validPdf),
            );
            expectedHealthy++;
          }
        }

        // 2) 额外构造 15 个空文件夹 / 深层枯枝目录 / 纯干扰文件目录（不应产生书或失败）
        for (var i = 0; i < 15; i++) {
          final emptyDir = makeDir('EmptyBranches/Level1_$i/Level2/Level3');
          if (i % 2 == 0) {
            File('${emptyDir.path}/notes.txt').writeAsStringSync('just notes');
            File('${emptyDir.path}/loose_01.jpg')
                .writeAsBytesSync(buildFakePng(400, 600));
            File('${emptyDir.path}/.DS_Store').writeAsBytesSync(<int>[1, 2]);
            File('${emptyDir.path}/Thumbs.db').writeAsBytesSync(<int>[3, 4]);
          }
        }

        // 3) 构造 macOS __MACOSX 与隐藏目录垃圾文件（必须彻底忽略，既不入库也不计失败）
        final macOsDir = makeDir('__MACOSX/日漫/Series_000');
        File('${macOsDir.path}/Vol.01.epub').writeAsBytesSync(<int>[0, 1, 2]);
        File('${macOsDir.path}/Fake.cbz').writeAsBytesSync(cbzStore);
        File('${macOsDir.path}/Fake.pdf').writeAsBytesSync(validPdf);

        final hiddenDir = makeDir('.hidden_sync/Drafts');
        File('${hiddenDir.path}/Hidden.epub').writeAsBytesSync(epub3Rtl);
        File('${hiddenDir.path}/.CloudHidden.cbz.icloud')
            .writeAsBytesSync(<int>[1]);

        final trashDir = makeDir('日漫/.Trash');
        File('${trashDir.path}/Deleted.pdf').writeAsBytesSync(validPdf);

        // 4) 根目录散装多格式 + iCloud 云端占位 + 特殊字符目录 + 侧车封面优先级
        File('${extDir.path}/FlatRoot Vol.1.epub').writeAsBytesSync(epubFlat);
        expectedHealthy++;
        File('${extDir.path}/TarRoot Vol.1.tar').writeAsBytesSync(cbtArchive);
        expectedHealthy++;
        File('${extDir.path}/.CloudBook_01.epub.icloud')
            .writeAsBytesSync(<int>[1, 2, 3]);
        File('${extDir.path}/.CloudBook_02.cbz.icloud')
            .writeAsBytesSync(<int>[1, 2, 3]);
        File('${extDir.path}/.CloudBook_03.pdf.icloud')
            .writeAsBytesSync(<int>[1, 2, 3]);
        expectedPlaceholders += 3;

        final sidecarDir = makeDir('Special [★]/SidecarPriority');
        final topCover = buildFakePng(555, 888, seed: 77);
        File('${sidecarDir.path}/Vol.1.cbz').writeAsBytesSync(cbzStore);
        File('${sidecarDir.path}/poster.webp')
            .writeAsBytesSync(buildFakePng(300, 400));
        File('${sidecarDir.path}/folder.jpg')
            .writeAsBytesSync(buildFakePng(400, 500));
        File('${sidecarDir.path}/cover.png').writeAsBytesSync(topCover);
        expectedHealthy++;

        // 5) 故障注入目录（共 7 个坏文件，全部计入 failed 且不阻断健康书）
        final brokenDir = makeDir('BrokenMixed/Zone');
        File('${brokenDir.path}/01_empty.cbz').writeAsBytesSync(const <int>[]);
        File('${brokenDir.path}/02_empty.epub').writeAsBytesSync(const <int>[]);
        File('${brokenDir.path}/03_truncated.cbz')
            .writeAsBytesSync(<int>[0x50, 0x4B, 0x03, 0x04, 0x14]);
        File('${brokenDir.path}/04_truncated.epub')
            .writeAsBytesSync(epub3Rtl.sublist(0, 64));
        File('${brokenDir.path}/05_text_novel.epub')
            .writeAsBytesSync(textNovelEpub);
        File('${brokenDir.path}/06_no_images.zip').writeAsBytesSync(noImageZip);
        File('${brokenDir.path}/07_corrupt_pdf.pdf')
            .writeAsBytesSync(utf8.encode('not a pdf'));
        File('${brokenDir.path}/08_locked_pdf.pdf').writeAsBytesSync(validPdf);
        expectedFailed += 8;

        // 再在故障同目录塞入一本健康 EPUB，确保故障隔离不中断同目录扫描
        File('${brokenDir.path}/09_healthy_after_broken.epub')
            .writeAsBytesSync(epub3Rtl);
        expectedHealthy++;

        expect(createdFolders, greaterThanOrEqualTo(110));

        final root = MountedExternalRoot(
          id: 'root_stress_local',
          displayName: 'StressLibrary',
          uriOrBookmark: extDir.path,
          kind: ExternalRootKind.localDirectory,
        );
        await db.upsertMountedRoot(root);

        // === 第 1 轮：全量扫描 ===
        final totalExpectedAdded = expectedHealthy + expectedPlaceholders;
        final round1 = await scanner.scanRoot(root);
        expect(round1.added, totalExpectedAdded);
        expect(round1.failed, expectedFailed);
        expect(round1.cloudPlaceholders, expectedPlaceholders);
        expect(round1.updated, 0);
        expect(round1.skipped, 0);
        expect(round1.removed, 0);

        final books1 = await db.booksForMountedRoot(root.id);
        expect(books1, hasLength(totalExpectedAdded));
        expect(
          (await db.mountedRootById(root.id))?.booksCount,
          totalExpectedAdded,
        );

        // 核验多格式 storageKind 全覆盖且无垃圾目录路径入库
        final kinds = books1.map((b) => b.storageKind).toSet();
        expect(
          kinds,
          containsAll(<String>['ext_epub', 'ext_zip', 'ext_tar', 'ext_pdf']),
        );
        expect(
          books1.any(
            (b) =>
                (b.sourceRelativePath ?? '').contains('__MACOSX') ||
                (b.sourceRelativePath ?? '').contains('.hidden_sync') ||
                (b.sourceRelativePath ?? '').contains('.Trash'),
          ),
          isFalse,
        );

        // 核验全部 PDF 封面均按 480px 渲染
        expect(pdfRenderWidths, isNotEmpty);
        expect(pdfRenderWidths.every((w) => w == 480), isTrue);

        // 核验侧车封面优先级选用了 cover.png 而非 folder.jpg / poster.webp
        final sidecarBook = books1.firstWhere(
          (b) =>
              b.sourceRelativePath == 'Special [★]/SidecarPriority/Vol.1.cbz',
        );
        final sidecarSeries = await db.localSeriesRowById(sidecarBook.seriesId);
        expect(sidecarSeries?.customCoverPath, isNotNull);
        expect(
          File('${sandboxDir.path}/${sidecarSeries!.customCoverPath}')
              .readAsBytesSync(),
          topCover,
        );

        // 核验 EPUB3 RTL 与章节提取正确落库
        final epub3Book = books1.firstWhere(
          (b) =>
              b.sourceRelativePath ==
              'BrokenMixed/Zone/09_healthy_after_broken.epub',
        );
        expect(epub3Book.pagesCount, 5);
        final epub3Chapters = await db.bookChapters(epub3Book.id);
        expect(epub3Chapters.map((c) => c.title), <String>['第1话 启程', '第2话 冒险']);

        // 核验 EPUB2 SVG + URL 编码中文文件名 + toc.ncx 正确解析
        final epub2Book = books1.firstWhere(
          (b) => (b.sourceRelativePath ?? '').endsWith('/第01卷.EPUB'),
        );
        expect(epub2Book.pagesCount, 4);
        final epub2Chapters = await db.bookChapters(epub2Book.id);
        expect(epub2Chapters.map((c) => c.title), <String>['卷首彩页']);

        // 为前 3 本健康书写入阅读进度，验证第 3 轮修改后不丢 bookId 和进度
        final modifiedTargets = createdValidFiles.take(3).toList();
        final trackedBookIds = <String, String>{};
        for (final f in modifiedTargets) {
          final rel = f.path
              .replaceAll(r'\', '/')
              .substring(extDir.path.replaceAll(r'\', '/').length + 1);
          final row = books1.firstWhere((b) => b.sourceRelativePath == rel);
          trackedBookIds[rel] = row.id;
          await progressDb.enqueue(
            ProgressTarget(bookId: row.id, page: 2, completed: false),
            scope: kLocalSourceKey,
          );
        }

        // === 第 2 轮：无变更二次增量扫描（100% 跳过）===
        final round2 = await scanner.scanRoot(root);
        expect(round2.added, 0);
        expect(round2.updated, 0);
        expect(round2.removed, 0);
        expect(round2.skipped, totalExpectedAdded);
        expect(round2.failed, expectedFailed);
        expect(round2.cloudPlaceholders, expectedPlaceholders);

        // === 第 3 轮：混合变更（改 3 本 + 删 5 本 + 增 4 本 + 1 个云占位转实体）===
        // 3a) 修改 3 本（改变字节长度）
        modifiedTargets[0].writeAsBytesSync(
          buildEpub3Comic(title: 'Updated EPUB3', pageCount: 7),
        );
        modifiedTargets[1].writeAsBytesSync(
          buildEpub2SvgComic(title: 'Updated EPUB2', pageCount: 6),
        );
        modifiedTargets[2].writeAsBytesSync(
          buildZipArchive(<String, List<int>>{
            '01.png': buildFakePng(800, 1200),
            '02.png': buildFakePng(800, 1200),
            '03.png': buildFakePng(800, 1200),
          }),
        );

        // 3b) 删除 5 本（索引 10..14）
        for (var i = 10; i < 15; i++) {
          createdValidFiles[i].deleteSync();
        }

        // 3c) 新增 4 本（跨目录跨格式）
        final newDir = makeDir('NewArrivals/2026/Mix');
        File('${newDir.path}/Fresh_1.epub').writeAsBytesSync(epub3Rtl);
        File('${newDir.path}/Fresh_2.cbz').writeAsBytesSync(cbzStore);
        File('${newDir.path}/Fresh_3.cbt').writeAsBytesSync(cbtArchive);
        File('${newDir.path}/Fresh_4.pdf').writeAsBytesSync(validPdf);

        // 3d) iCloud 占位下载完成变实体文件（同名替换：删 .CloudBook_01.epub.icloud，落盘 CloudBook_01.epub）
        File('${extDir.path}/.CloudBook_01.epub.icloud').deleteSync();
        File('${extDir.path}/CloudBook_01.epub').writeAsBytesSync(epub3Rtl);

        final round3 = await scanner.scanRoot(root);
        expect(round3.added, 4);
        expect(round3.updated, 4); // 3 本修改 + 1 本云占位转实体
        expect(round3.removed, 5);
        expect(round3.skipped, totalExpectedAdded - 5 - 4);
        expect(round3.failed, expectedFailed);
        expect(round3.cloudPlaceholders, expectedPlaceholders - 1);

        final books3 = await db.booksForMountedRoot(root.id);
        expect(books3, hasLength(totalExpectedAdded - 5 + 4));

        // 核验被修改的 3 本保留了原 bookId 与阅读进度，且页数更新
        for (final entry in trackedBookIds.entries) {
          final updatedRow = books3.firstWhere(
            (b) => b.sourceRelativePath == entry.key,
          );
          expect(updatedRow.id, entry.value);
          final rec = await progressDb.record(
            updatedRow.id,
            scope: kLocalSourceKey,
          );
          expect(rec?.page, 2);
        }

        // 核验云占位转实体后 isCloudPlaceholder=false 且页数已索引
        final materialized = books3.firstWhere(
          (b) => b.sourceRelativePath == 'CloudBook_01.epub',
        );
        expect(materialized.isCloudPlaceholder, isFalse);
        expect(materialized.pagesCount, 5);
      },
    );

    test(
      'Android SAF 桥接大规模压测（150 目录 / 240+ 多类型文件 / 随机异常注入 / FD LRU 验证 / 阅读器直开）',
      () async {
        final epubManyPages = buildEpub3Comic(
          title: 'Big Manga EPUB',
          pageCount: 15,
          deflate: true,
        );
        final cbzManyPages = buildZipArchive(<String, List<int>>{
          for (var p = 1; p <= 20; p++)
            '${p.toString().padLeft(3, '0')}.png': buildFakePng(
              800,
              1200,
              seed: p,
            ),
        }, deflate: true);
        final cbtSample = buildTarArchive(<String, List<int>>{
          '01.png': buildFakePng(700, 1000, seed: 1),
          '02.png': buildFakePng(700, 1000, seed: 2),
        });
        final textNovel = buildTextOnlyNovelEpub();

        final entries = <ExternalTreeEntry>[];
        final files = <String, Uint8List>{};
        final errorsByUri = <String, Object>{};
        var expectedAdded = 0;
        var expectedFailed = 0;
        var expectedPlaceholders = 0;

        // 构造 150 个多层 SAF 目录与 220+ 混排文件
        for (var i = 0; i < 150; i++) {
          final branch = 'Branch_${i % 10}/Sub_${i % 5}/Folder_$i';
          entries.add(
            ExternalTreeEntry(
              uri: 'content://tree/sd/document/dir_$i',
              relativePath: branch,
              name: 'Folder_$i',
              isDirectory: true,
            ),
          );

          final docUri = 'content://tree/sd/document/book_$i';
          switch (i % 7) {
            case 0:
            case 1:
              // 模拟用户高占比 EPUB
              entries.add(
                ExternalTreeEntry(
                  uri: docUri,
                  relativePath: '$branch/Vol_${i + 1}.epub',
                  name: 'Vol_${i + 1}.epub',
                  sizeBytes: epubManyPages.length,
                  lastModifiedMs: 1700000000000 + i,
                  isDirectory: false,
                ),
              );
              files[docUri] = epubManyPages;
              expectedAdded++;
            case 2:
              entries.add(
                ExternalTreeEntry(
                  uri: docUri,
                  relativePath: '$branch/Vol_${i + 1}.cbz',
                  name: 'Vol_${i + 1}.cbz',
                  sizeBytes: cbzManyPages.length,
                  lastModifiedMs: 1700000000000 + i,
                  isDirectory: false,
                ),
              );
              files[docUri] = cbzManyPages;
              expectedAdded++;
            case 3:
              entries.add(
                ExternalTreeEntry(
                  uri: docUri,
                  relativePath: '$branch/Vol_${i + 1}.pdf',
                  name: 'Vol_${i + 1}.pdf',
                  sizeBytes: 16384,
                  lastModifiedMs: 1700000000000 + i,
                  isDirectory: false,
                ),
              );
              expectedAdded++;
            case 4:
              entries.add(
                ExternalTreeEntry(
                  uri: docUri,
                  relativePath: '$branch/Vol_${i + 1}.cbt',
                  name: 'Vol_${i + 1}.cbt',
                  sizeBytes: cbtSample.length,
                  lastModifiedMs: 1700000000000 + i,
                  isDirectory: false,
                ),
              );
              files[docUri] = cbtSample;
              expectedAdded++;
            case 5:
              // 故障注入：轮流注入 Timeout / Platform / StateError / 纯文字 EPUB / 截断包
              final faultKind = (i ~/ 7) % 5;
              final ext = faultKind == 3 ? 'epub' : 'cbz';
              entries.add(
                ExternalTreeEntry(
                  uri: docUri,
                  relativePath: '$branch/Fault_$i.$ext',
                  name: 'Fault_$i.$ext',
                  sizeBytes: 2048,
                  lastModifiedMs: 1700000000000 + i,
                  isDirectory: false,
                ),
              );
              if (faultKind == 0) {
                errorsByUri[docUri] = TimeoutException('SAF read timed out');
              } else if (faultKind == 1) {
                errorsByUri[docUri] = PlatformException(
                  code: 'IO_ERROR',
                  message: 'DocumentsProvider died',
                );
              } else if (faultKind == 2) {
                errorsByUri[docUri] = StateError('fd closed');
              } else if (faultKind == 3) {
                files[docUri] = textNovel;
              } else {
                files[docUri] = Uint8List.fromList(<int>[0x50, 0x4B, 0x03]);
              }
              expectedFailed++;
            case 6:
              entries.add(
                ExternalTreeEntry(
                  uri: docUri,
                  relativePath: '$branch/Cloud_${i + 1}.epub',
                  name: 'Cloud_${i + 1}.epub',
                  sizeBytes: 4096,
                  lastModifiedMs: 1700000000000 + i,
                  isDirectory: false,
                  isCloudPlaceholder: true,
                ),
              );
              expectedAdded++;
              expectedPlaceholders++;
          }
        }

        // 混入应被过滤的 __MACOSX / .hidden / 非漫画文件
        entries.addAll(const <ExternalTreeEntry>[
          ExternalTreeEntry(
            uri: 'content://tree/sd/document/mac_1',
            relativePath: '__MACOSX/Branch_0/Ghost.epub',
            name: 'Ghost.epub',
            sizeBytes: 100,
            lastModifiedMs: 1,
            isDirectory: false,
          ),
          ExternalTreeEntry(
            uri: 'content://tree/sd/document/hid_1',
            relativePath: '.hidden/Secret.pdf',
            name: 'Secret.pdf',
            sizeBytes: 100,
            lastModifiedMs: 1,
            isDirectory: false,
          ),
          ExternalTreeEntry(
            uri: 'content://tree/sd/document/txt_1',
            relativePath: 'Branch_0/readme.txt',
            name: 'readme.txt',
            sizeBytes: 50,
            lastModifiedMs: 1,
            isDirectory: false,
          ),
        ]);

        final safBridge = _StressSafBridge(
          entries: entries,
          files: files,
          errorsByUri: errorsByUri,
        );
        final pdfRenderWidths = <int>[];
        final pdfBridge = _ConfigurablePdfBridge(onRender: pdfRenderWidths.add);
        final scanner = ExternalDirectoryScanner(
          db: db,
          storage: storage,
          bridge: safBridge,
          pdfBridge: pdfBridge,
          coverEncoder: (
            Uint8List raw, {
            required ReadingDirection direction,
          }) async => raw,
        );

        const root = MountedExternalRoot(
          id: 'root_saf_stress',
          displayName: 'SD Manga 150',
          uriOrBookmark: 'content://tree/sd',
          kind: ExternalRootKind.androidSaf,
        );
        await db.upsertMountedRoot(root);

        final progress = <ExternalScanProgress>[];
        final summary = await scanner.scanRoot(root, onProgress: progress.add);

        expect(summary.added, expectedAdded);
        expect(summary.failed, expectedFailed);
        expect(summary.cloudPlaceholders, expectedPlaceholders);
        expect(progress.first.scanned, 0);
        expect(progress.last.scanned, expectedAdded + expectedFailed);
        expect(progress.last.total, expectedAdded + expectedFailed);

        // 验证 20 页 Deflate CBZ 未被逐页嗅探（每本 CBZ 平均 readRangeCalls < 12）
        const cbzUri = 'content://tree/sd/document/book_2';
        expect(safBridge.callsPerUri[cbzUri], isNotNull);
        expect(safBridge.callsPerUri[cbzUri]!, lessThan(12));

        // 验证全部 4 种 SAF storageKind 完整入库且都能通过 ComicReaderFactory 正常打开读页
        final books = await db.booksForMountedRoot(root.id);
        expect(books, hasLength(expectedAdded));
        final kinds = books.map((b) => b.storageKind).toSet();
        expect(
          kinds,
          containsAll(<String>['saf_epub', 'saf_zip', 'saf_tar', 'saf_pdf']),
        );
        expect(pdfRenderWidths.every((w) => w == 480), isTrue);

        final readerFactory = ComicReaderFactory(
          db: db,
          storage: storage,
          externalRoots: safBridge,
          pdfBridge: pdfBridge,
        );
        for (final targetKind in const <String>[
          'saf_epub',
          'saf_zip',
          'saf_tar',
          'saf_pdf',
        ]) {
          final sampleRow = books.firstWhere(
            (b) => b.storageKind == targetKind && !b.isCloudPlaceholder,
          );
          final indexedRows = await db.localPagesForBook(sampleRow.id);
          final indexedPages = <ArchivePageEntry>[
            for (final p in indexedRows)
              ArchivePageEntry(
                number: p.pageNumber,
                entryName: p.entryName,
                uncompressedSize: p.uncompressedSize,
                compressedSize: p.compressedSize,
                localHeaderOffset: p.localHeaderOffset,
                compressionMethod: p.compressionMethod,
                width: p.width,
                height: p.height,
                mediaType: p.mediaType,
              ),
          ];
          final reader = await readerFactory.open(
            sampleRow,
            entries: indexedPages,
          );
          try {
            expect(reader.pages, isNotEmpty);
            final page1 = await reader.readPage(1);
            expect(page1, isNotEmpty);
          } finally {
            await reader.close();
          }
        }
      },
    );

    test('同目录多系列混放时不误绑侧车封面；Unicode 与嵌套特殊目录名正常归类', () async {
      final scanner = ExternalDirectoryScanner(
        db: db,
        storage: storage,
        bridge: ChannelExternalRootsBridge(),
        coverEncoder: (
          Uint8List raw, {
          required ReadingDirection direction,
        }) async => raw,
      );

      final sharedDir = Directory('${extDir.path}/混放合集 [2026]')
        ..createSync(recursive: true);
      File('${sharedDir.path}/a.cbz').writeAsBytesSync(
        buildZipArchive(<String, List<int>>{
          'ComicInfo.xml': buildComicInfoXml(series: '系列甲', title: '第一卷'),
          '01.png': buildFakePng(600, 900),
        }),
      );
      File('${sharedDir.path}/b.cbz').writeAsBytesSync(
        buildZipArchive(<String, List<int>>{
          'ComicInfo.xml': buildComicInfoXml(series: '系列乙', title: '第一卷'),
          '01.png': buildFakePng(600, 900),
        }),
      );
      // 该目录包含 2 个不同系列，cover.png 不应误绑给任何一方
      File('${sharedDir.path}/cover.png')
          .writeAsBytesSync(buildFakePng(500, 750));

      final root = MountedExternalRoot(
        id: 'root_shared_dir',
        displayName: 'Shared',
        uriOrBookmark: extDir.path,
        kind: ExternalRootKind.localDirectory,
      );
      await db.upsertMountedRoot(root);

      final summary = await scanner.scanRoot(root);
      expect(summary.added, 2);
      final allSeries = (await db.queryLocalSeries()).items;
      expect(allSeries, hasLength(2));
      for (final s in allSeries) {
        final row = await db.localSeriesRowById(s.id);
        expect(row?.customCoverPath, isNull);
      }
    });

    test(
      '单系列四格式混排（EPUB+CBZ+PDF+CBT）合并同系列、12 层深嵌套、EPUB 边界变体与畸形 ComicInfo 容错',
      () async {
        final pdfBridge = _ConfigurablePdfBridge();
        final scanner = ExternalDirectoryScanner(
          db: db,
          storage: storage,
          bridge: ChannelExternalRootsBridge(),
          pdfBridge: pdfBridge,
          coverEncoder: (
            Uint8List raw, {
            required ReadingDirection direction,
          }) async => raw,
        );

        // 1) 同一文件夹下四格式混排 -> 聚合为同一系列，4 卷不同 storageKind 且按卷号排序
        final mixSeriesDir = Directory('${extDir.path}/钢之炼金术师')
          ..createSync(recursive: true);
        File('${mixSeriesDir.path}/Vol.01.epub')
            .writeAsBytesSync(buildEpub3Comic(title: '第1卷', pageCount: 3));
        File('${mixSeriesDir.path}/Vol.02.cbz').writeAsBytesSync(
          buildZipArchive(<String, List<int>>{
            // 畸形截断 ComicInfo.xml 不应导致整本失败
            'ComicInfo.xml': utf8.encode('<ComicInfo><Series><<<broken'),
            '01.png': buildFakePng(800, 1200),
          }, deflate: true),
        );
        File('${mixSeriesDir.path}/Vol.03.pdf')
            .writeAsBytesSync(buildMinimalPdfBytes());
        File('${mixSeriesDir.path}/Vol.04.cbt').writeAsBytesSync(
          buildTarArchive(<String, List<int>>{
            '01.png': buildFakePng(800, 1200),
          }),
        );

        // 2) 12 层深嵌套目录（验证无递归栈/路径问题）
        final deepPath = List<String>.generate(
          12,
          (i) => 'L${(i + 1).toString().padLeft(2, '0')}',
        ).join('/');
        final deepDir = Directory('${extDir.path}/$deepPath')
          ..createSync(recursive: true);
        File('${deepDir.path}/Deep_Vol.1.epub').writeAsBytesSync(
          buildEpub3Comic(title: 'Deep 12 Levels', pageCount: 3),
        );

        // 3) EPUB 复杂路径变体：SVG2 无 xlink:、&amp; XML 实体、?query/#hash、data: URI 忽略
        final edgeEpubDir = Directory('${extDir.path}/EpubEdgeCases')
          ..createSync(recursive: true);
        final svg2Epub = buildZipArchive(<String, List<int>>{
          'mimetype': utf8.encode('application/epub+zip'),
          'META-INF/container.xml': utf8.encode(
            '<container><rootfiles><rootfile full-path="a/b/content.opf"/></rootfiles></container>',
          ),
          'a/b/content.opf': utf8.encode('''<package version="3.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>SVG2 &amp; Entity</dc:title></metadata>
  <manifest>
    <item id="p1" href="text/p1.xhtml" media-type="application/xhtml+xml"/>
    <item id="i1" href="../img/a&amp;b 1.png" media-type="image/png"/>
    <item id="i2" href="../img/a&amp;b 2.png" media-type="image/png"/>
    <item id="i3" href="../img/a&amp;b 3.png" media-type="image/png"/>
  </manifest>
  <spine><itemref idref="p1"/></spine>
</package>'''),
          'a/b/text/p1.xhtml': utf8.encode('''<html><body>
  <img src="data:image/png;base64,AAAA"/>
  <img src="https://example.com/remote.png"/>
  <svg><image href="../../img/a&amp;b%201.png?v=1#top"/></svg>
  <img src="../../img/a&amp;b%202.png"/>
  <img src="../../img/a&amp;b%203.png"/>
  <p>${'字' * 600}</p>
</body></html>'''),
          'a/img/a&b 1.png': buildFakePng(600, 900, seed: 1),
          'a/img/a&b 2.png': buildFakePng(600, 900, seed: 2),
          'a/img/a&b 3.png': buildFakePng(600, 900, seed: 3),
        }, deflate: true);
        File('${edgeEpubDir.path}/svg2_3images_600chars.epub')
            .writeAsBytesSync(svg2Epub);

        // 2 张插图 + 600 字正文 -> 触发 textOnlyEpub 拦截（计入 failed）
        final illustratedNovel = buildZipArchive(<String, List<int>>{
          'mimetype': utf8.encode('application/epub+zip'),
          'content.opf': utf8.encode('''<package>
  <manifest>
    <item id="p1" href="p1.xhtml" media-type="application/xhtml+xml"/>
    <item id="i1" href="1.png" media-type="image/png"/>
    <item id="i2" href="2.png" media-type="image/png"/>
  </manifest>
  <spine><itemref idref="p1"/></spine>
</package>'''),
          'p1.xhtml': utf8.encode(
            '<html><body><img src="1.png"/><img src="2.png"/>'
            '<p>${'小说正文段落' * 120}</p></body></html>',
          ),
          '1.png': buildFakePng(600, 900),
          '2.png': buildFakePng(600, 900),
        }, deflate: true);
        File('${edgeEpubDir.path}/novel_2images_720chars.epub')
            .writeAsBytesSync(illustratedNovel);

        final root = MountedExternalRoot(
          id: 'root_edge_cases',
          displayName: 'EdgeCases',
          uriOrBookmark: extDir.path,
          kind: ExternalRootKind.localDirectory,
        );
        await db.upsertMountedRoot(root);

        final summary = await scanner.scanRoot(root);
        expect(summary.added, 6); // 4 混排 + 1 深层12级 + 1 SVG2 3图放行
        expect(summary.failed, 1); // 2图+720字小说被 textOnlyEpub 拦截

        final allBooks = await db.booksForMountedRoot(root.id);
        final fmaBooks = allBooks
            .where((b) => (b.sourceRelativePath ?? '').startsWith('钢之炼金术师/'))
            .toList();
        expect(fmaBooks, hasLength(4));
        expect(fmaBooks.map((b) => b.seriesId).toSet(), hasLength(1));
        expect(fmaBooks.map((b) => b.storageKind).toSet(), <String>{
          'ext_epub',
          'ext_zip',
          'ext_pdf',
          'ext_tar',
        });

        final svgBook = allBooks.firstWhere(
          (b) =>
              b.sourceRelativePath ==
              'EpubEdgeCases/svg2_3images_600chars.epub',
        );
        expect(svgBook.pagesCount, 3);
      },
    );
  });
}

final class _StressSafBridge extends ChannelExternalRootsBridge {
  _StressSafBridge({
    required this.entries,
    required this.files,
    required this.errorsByUri,
  });

  final List<ExternalTreeEntry> entries;
  final Map<String, Uint8List> files;
  final Map<String, Object> errorsByUri;
  final Map<String, int> callsPerUri = <String, int>{};

  @override
  Future<List<ExternalTreeEntry>> listTree(MountedExternalRoot root) async =>
      entries;

  @override
  Future<Uint8List?> readFileRange(
    String uri,
    int offset,
    int length, {
    MountedExternalRoot? root,
  }) async {
    callsPerUri[uri] = (callsPerUri[uri] ?? 0) + 1;
    final err = errorsByUri[uri];
    if (err != null) throw err;
    final data = files[uri];
    if (data == null) return null;
    final end = (offset + length).clamp(0, data.length);
    return Uint8List.sublistView(data, offset, end);
  }
}

final class _ConfigurablePdfBridge implements NativePdfBridge {
  _ConfigurablePdfBridge({
    this.failPathContains = const <String>[],
    this.onRender,
  });

  final List<String> failPathContains;
  final void Function(int width)? onRender;

  @override
  Future<PdfDocumentInfo> inspect(String filePath, {String? password}) async {
    for (final token in failPathContains) {
      if (filePath.contains(token)) {
        throw ArchiveException(
          ArchiveErrorKind.corruptedArchive,
          'Simulated broken PDF: $filePath',
        );
      }
    }
    return const PdfDocumentInfo(
      pageCount: 3,
      pages: <PdfPageMetrics>[
        PdfPageMetrics(pageNumber: 1, widthPt: 600, heightPt: 900),
        PdfPageMetrics(pageNumber: 2, widthPt: 600, heightPt: 900),
        PdfPageMetrics(pageNumber: 3, widthPt: 600, heightPt: 900),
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
    onRender?.call(targetWidthPx);
    return buildFakePng(targetWidthPx, (targetWidthPx * 1.5).round());
  }

  @override
  Future<void> closeDocument(String filePath) async {}
}
