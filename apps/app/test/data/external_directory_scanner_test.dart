import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/local/external_directory_scanner.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/local/local_comic_importer_models.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_platform/yomu_platform.dart';
import 'package:yomu_sync/yomu_sync.dart';

Uint8List _fakePng(int width, int height) {
  final b = ByteData(32)
    ..setUint32(16, width)
    ..setUint32(20, height);
  final bytes = b.buffer.asUint8List();
  bytes.setRange(0, 8, const <int>[
    0x89,
    0x50,
    0x4E,
    0x47,
    0x0D,
    0x0A,
    0x1A,
    0x0A,
  ]);
  bytes.setRange(12, 16, const <int>[0x49, 0x48, 0x44, 0x52]);
  return bytes;
}

Uint8List _buildCbz(Map<String, List<int>> entries) {
  final out = BytesBuilder();
  final cd = BytesBuilder();
  for (final e in entries.entries) {
    final offset = out.length;
    final nameBytes = utf8.encode(e.key);
    final data = Uint8List.fromList(e.value);
    final lfh = ByteData(30)
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 0x0800, Endian.little)
      ..setUint16(8, 0, Endian.little)
      ..setUint32(18, data.length, Endian.little)
      ..setUint32(22, data.length, Endian.little)
      ..setUint16(26, nameBytes.length, Endian.little);
    out
      ..add(lfh.buffer.asUint8List())
      ..add(nameBytes)
      ..add(data);

    final cdfh = ByteData(46)
      ..setUint32(0, 0x02014b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 20, Endian.little)
      ..setUint16(8, 0x0800, Endian.little)
      ..setUint16(10, 0, Endian.little)
      ..setUint32(20, data.length, Endian.little)
      ..setUint32(24, data.length, Endian.little)
      ..setUint16(28, nameBytes.length, Endian.little)
      ..setUint32(42, offset, Endian.little);
    cd
      ..add(cdfh.buffer.asUint8List())
      ..add(nameBytes);
  }
  final cdOffset = out.length;
  final cdBytes = cd.takeBytes();
  out.add(cdBytes);
  final eocd = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint16(8, entries.length, Endian.little)
    ..setUint16(10, entries.length, Endian.little)
    ..setUint32(12, cdBytes.length, Endian.little)
    ..setUint32(16, cdOffset, Endian.little);
  out.add(eocd.buffer.asUint8List());
  return out.takeBytes();
}

void main() {
  group('LMB-09 ExternalDirectoryScanner 后台增量目录扫描与 iOS Files 自发现', () {
    late Directory extDir;
    late Directory sandboxDir;
    late LocalCatalogDatabase db;
    late ProgressDatabase progressDb;
    late ExternalDirectoryScanner scanner;

    setUp(() {
      extDir = Directory.systemTemp.createTempSync('yomu_scan_ext_');
      sandboxDir = Directory.systemTemp.createTempSync('yomu_scan_sb_');
      db = LocalCatalogDatabase(NativeDatabase.memory());
      progressDb = ProgressDatabase(NativeDatabase.memory());
      scanner = ExternalDirectoryScanner(
        db: db,
        progressDb: progressDb,
        storage: LocalComicsStorage(rootResolver: () async => sandboxDir),
        bridge: ChannelExternalRootsBridge(),
        coverEncoder: (
          Uint8List raw, {
          required ReadingDirection direction,
        }) async => raw,
      );
    });

    tearDown(() async {
      await db.close();
      await progressDb.close();
      if (extDir.existsSync()) extDir.deleteSync(recursive: true);
      if (sandboxDir.existsSync()) sandboxDir.deleteSync(recursive: true);
    });

    test('增量扫描支持首次全量、二次零开销跳过、文件修改保留 bookId/进度、删除清理索引与 iCloud 占位', () async {
      final sub = Directory('${extDir.path}/Frieren')..createSync();
      final vol1 = File('${sub.path}/Vol.1.cbz')
        ..writeAsBytesSync(
          _buildCbz(<String, List<int>>{'01.png': _fakePng(800, 1200)}),
        );
      final vol2 = File('${sub.path}/Vol.2.cbz')
        ..writeAsBytesSync(
          _buildCbz(<String, List<int>>{'01.png': _fakePng(800, 1200)}),
        );
      File('${sub.path}/.Vol.3.cbz.icloud').writeAsBytesSync(<int>[1, 2, 3]);

      final root = MountedExternalRoot(
        id: 'root_test',
        displayName: 'Comics',
        uriOrBookmark: extDir.path,
        kind: ExternalRootKind.localDirectory,
      );
      await db.upsertMountedRoot(root);

      // 1) 首次扫描：新增 3 本（含 1 个 iCloud 占位）
      final first = await scanner.scanRoot(root);
      expect(first.added, 3);
      expect(first.skipped, 0);
      expect(first.cloudPlaceholders, 1);

      final booksAfterFirst = await db.booksForMountedRoot(root.id);
      final vol1Row = booksAfterFirst.firstWhere(
        (b) => b.sourceRelativePath == 'Frieren/Vol.1.cbz',
      );
      // 写入阅读进度，验证后续增量更新保留原 bookId 不丢进度
      await progressDb.enqueue(
        ProgressTarget(bookId: vol1Row.id, page: 1, completed: true),
        scope: kLocalSourceKey,
      );

      // 2) 未变更二次扫描：全部跳过
      final second = await scanner.scanRoot(root);
      expect(second.added, 0);
      expect(second.updated, 0);
      expect(second.skipped, 3);
      expect(second.removed, 0);

      // 3) 修改 Vol.1（增加一页）、删除 Vol.2、新增 Vol.4
      vol1.writeAsBytesSync(
        _buildCbz(<String, List<int>>{
          '01.png': _fakePng(800, 1200),
          '02.png': _fakePng(800, 1200),
        }),
      );
      vol2.deleteSync();
      File('${sub.path}/Vol.4.cbz').writeAsBytesSync(
        _buildCbz(<String, List<int>>{'01.png': _fakePng(800, 1200)}),
      );

      final third = await scanner.scanRoot(root);
      expect(third.added, 1);
      expect(third.updated, 1);
      expect(third.removed, 1);
      expect(third.skipped, 1); // .Vol.3.cbz.icloud 未变

      final booksAfterThird = await db.booksForMountedRoot(root.id);
      final updatedVol1 = booksAfterThird.firstWhere(
        (b) => b.sourceRelativePath == 'Frieren/Vol.1.cbz',
      );
      expect(updatedVol1.id, vol1Row.id);
      expect(updatedVol1.pagesCount, 2);
      final progress = await progressDb.record(
        updatedVol1.id,
        scope: kLocalSourceKey,
      );
      expect(progress?.completed, isTrue);
    });

    test(
      'discoverAndScanDocumentsDirectory 自动注册 iOS Files.app 挂载根并入库',
      () async {
        File('${extDir.path}/Bocchi Vol.1.cbz').writeAsBytesSync(
          _buildCbz(<String, List<int>>{'01.png': _fakePng(800, 1200)}),
        );

        final summary = await scanner.discoverAndScanDocumentsDirectory(extDir);
        expect(summary.added, 1);

        final rootRow = await db.mountedRootById(kIosFilesRootId);
        expect(rootRow, isNotNull);
        expect(rootRow!.booksCount, 1);
        expect((await db.queryLocalSeries()).items.single.title, 'Bocchi');
      },
    );

    test('scanRoot 自动识别同级 cover.png 侧车封面绑定到系列且不产生假书', () async {
      final sub = Directory('${extDir.path}/Kimetsu')..createSync();
      final coverBytes = _fakePng(620, 930);
      File('${sub.path}/Vol.1.cbz').writeAsBytesSync(
        _buildCbz(<String, List<int>>{'01.png': _fakePng(800, 1200)}),
      );
      File('${sub.path}/cover.png').writeAsBytesSync(coverBytes);

      final root = MountedExternalRoot(
        id: 'root_cover_test',
        displayName: 'Manga',
        uriOrBookmark: extDir.path,
        kind: ExternalRootKind.localDirectory,
      );
      await db.upsertMountedRoot(root);

      final summary = await scanner.scanRoot(root);
      expect(summary.added, 1);

      final series = (await db.queryLocalSeries()).items.single;
      expect(series.booksCount, 1);
      final seriesRow = await db.localSeriesRowById(series.id);
      expect(seriesRow?.customCoverPath, isNotNull);
      expect(
        File('${sandboxDir.path}/${seriesRow!.customCoverPath}')
            .readAsBytesSync(),
        coverBytes,
      );
    });

    test('损坏压缩包计入 failed 且不阻断同目录其他健康压缩包入库（P2-6）', () async {
      final sub = Directory('${extDir.path}/Mixed')..createSync();
      File('${sub.path}/bad.cbz')
          .writeAsBytesSync(<int>[0x50, 0x4B, 0x03, 0x04]);
      File('${sub.path}/good.cbz').writeAsBytesSync(
        _buildCbz(<String, List<int>>{'01.png': _fakePng(800, 1200)}),
      );

      final root = MountedExternalRoot(
        id: 'root_mixed',
        displayName: 'Mixed',
        uriOrBookmark: extDir.path,
        kind: ExternalRootKind.localDirectory,
      );
      await db.upsertMountedRoot(root);

      final summary = await scanner.scanRoot(root);
      expect(summary.added, 1);
      expect(summary.failed, 1);
      expect((await db.booksForMountedRoot(root.id)), hasLength(1));
    });

    test(
      'SAF/Bridge 外部目录挂载按 ExternalRangeByteSource 入库 saf_zip 并回调进度（P2-6）',
      () async {
        final cbzBytes = _buildCbz(<String, List<int>>{
          '01.png': _fakePng(640, 960),
        });
        final fakeBridge = _FakeSafBridge(
          entries: <ExternalTreeEntry>[
            ExternalTreeEntry(
              uri: 'content://tree/manga/Vol.1.cbz',
              relativePath: 'Naruto/Vol.1.cbz',
              name: 'Vol.1.cbz',
              sizeBytes: cbzBytes.length,
              lastModifiedMs: 1700000000000,
              isDirectory: false,
            ),
          ],
          files: <String, Uint8List>{
            'content://tree/manga/Vol.1.cbz': cbzBytes,
          },
        );
        final safScanner = ExternalDirectoryScanner(
          db: db,
          storage: LocalComicsStorage(rootResolver: () async => sandboxDir),
          bridge: fakeBridge,
          coverEncoder: (
            Uint8List raw, {
            required ReadingDirection direction,
          }) async => raw,
        );
        const root = MountedExternalRoot(
          id: 'root_saf_1',
          displayName: 'SD Card',
          uriOrBookmark: 'content://tree/manga',
          kind: ExternalRootKind.androidSaf,
        );
        await db.upsertMountedRoot(root);

        final progressEvents = <ExternalScanProgress>[];
        final summary = await safScanner.scanRoot(
          root,
          onProgress: progressEvents.add,
        );

        expect(summary.added, 1);
        expect(summary.failed, 0);
        expect(progressEvents.length, greaterThanOrEqualTo(2));
        expect(progressEvents.last.scanned, 1);
        expect(progressEvents.last.total, 1);

        final books = await db.booksForMountedRoot(root.id);
        expect(books, hasLength(1));
        expect(books.single.storageKind, 'saf_zip');
        expect((await db.mountedRootById(root.id))?.booksCount, 1);
      },
    );

    test('多级子目录隔离不同系列与各自侧车封面，且清空目录后 booksCount 归零（P2-6）', () async {
      final dirA = Directory('${extDir.path}/Author/SeriesA')
        ..createSync(recursive: true);
      final dirB = Directory('${extDir.path}/Author/SeriesB')
        ..createSync(recursive: true);
      final coverA = _fakePng(500, 750);
      final coverB = _fakePng(600, 900);
      File('${dirA.path}/Vol.1.cbz').writeAsBytesSync(
        _buildCbz(<String, List<int>>{'01.png': _fakePng(800, 1200)}),
      );
      File('${dirA.path}/cover.png').writeAsBytesSync(coverA);
      File('${dirB.path}/Vol.1.cbz').writeAsBytesSync(
        _buildCbz(<String, List<int>>{'01.png': _fakePng(800, 1200)}),
      );
      File('${dirB.path}/cover.png').writeAsBytesSync(coverB);

      final root = MountedExternalRoot(
        id: 'root_nested',
        displayName: 'Nested',
        uriOrBookmark: extDir.path,
        kind: ExternalRootKind.localDirectory,
      );
      await db.upsertMountedRoot(root);

      final first = await scanner.scanRoot(root);
      expect(first.added, 2);

      final allSeries = (await db.queryLocalSeries()).items;
      expect(allSeries, hasLength(2));

      // 删除外部目录内全部书后复扫：清理全部索引，booksCount 归零。
      File('${dirA.path}/Vol.1.cbz').deleteSync();
      File('${dirB.path}/Vol.1.cbz').deleteSync();
      final second = await scanner.scanRoot(root);
      expect(second.removed, 2);
      expect(await db.booksForMountedRoot(root.id), isEmpty);
      expect((await db.mountedRootById(root.id))?.booksCount, 0);
    });

    test('discoverAndScanDocumentsDirectory 目录不存在时温和返回空统计且不建根（P2-6）', () async {
      final missing = Directory('${extDir.path}/does_not_exist');
      final summary = await scanner.discoverAndScanDocumentsDirectory(missing);
      expect(summary.added, 0);
      expect(summary.failed, 0);
      expect(await db.mountedRootById(kIosFilesRootId), isNull);
    });

    test('SAF 外部挂载支持原位索引 PDF（saf_pdf + 480px 封面）与 PDF 云占位', () async {
      final renderedWidths = <int>[];
      final fakePdf = _FakeNativePdfBridge(onRender: renderedWidths.add);
      final fakeBridge = _FakeSafBridge(
        entries: const <ExternalTreeEntry>[
          ExternalTreeEntry(
            uri: 'content://tree/docs/Vol.1.pdf',
            relativePath: 'MyManga/Vol.1.pdf',
            name: 'Vol.1.pdf',
            sizeBytes: 4096,
            lastModifiedMs: 1700000001000,
            isDirectory: false,
          ),
          ExternalTreeEntry(
            uri: 'content://tree/docs/.Vol.2.pdf.icloud',
            relativePath: 'MyManga/Vol.2.pdf',
            name: 'Vol.2.pdf',
            sizeBytes: 2048,
            lastModifiedMs: 1700000002000,
            isDirectory: false,
            isCloudPlaceholder: true,
          ),
        ],
        files: const <String, Uint8List>{},
      );
      final pdfScanner = ExternalDirectoryScanner(
        db: db,
        storage: LocalComicsStorage(rootResolver: () async => sandboxDir),
        bridge: fakeBridge,
        pdfBridge: fakePdf,
        coverEncoder: (
          Uint8List raw, {
          required ReadingDirection direction,
        }) async => raw,
      );
      const root = MountedExternalRoot(
        id: 'root_saf_pdf',
        displayName: 'SD Docs',
        uriOrBookmark: 'content://tree/docs',
        kind: ExternalRootKind.androidSaf,
      );
      await db.upsertMountedRoot(root);

      final summary = await pdfScanner.scanRoot(root);
      expect(summary.added, 2);
      expect(summary.failed, 0);
      expect(summary.cloudPlaceholders, 1);
      expect(renderedWidths, <int>[480]);

      final books = await db.booksForMountedRoot(root.id);
      expect(books, hasLength(2));
      for (final b in books) {
        expect(b.storageKind, 'saf_pdf');
      }
    });

    test('扫描阶段关闭全页宽高嗅探，避免对多页压缩包逐页发起 SAF 区间读', () async {
      final cbzBytes = _buildCbz(<String, List<int>>{
        for (var i = 1; i <= 25; i++)
          '${i.toString().padLeft(3, '0')}.png': _fakePng(800, 1200),
      });
      final fakeBridge = _FakeSafBridge(
        entries: <ExternalTreeEntry>[
          ExternalTreeEntry(
            uri: 'content://tree/manga/ManyPages.cbz',
            relativePath: 'ManyPages.cbz',
            name: 'ManyPages.cbz',
            sizeBytes: cbzBytes.length,
            lastModifiedMs: 1700000003000,
            isDirectory: false,
          ),
        ],
        files: <String, Uint8List>{
          'content://tree/manga/ManyPages.cbz': cbzBytes,
        },
      );
      final safScanner = ExternalDirectoryScanner(
        db: db,
        storage: LocalComicsStorage(rootResolver: () async => sandboxDir),
        bridge: fakeBridge,
        coverEncoder: (
          Uint8List raw, {
          required ReadingDirection direction,
        }) async => raw,
      );
      const root = MountedExternalRoot(
        id: 'root_fast_scan',
        displayName: 'Fast',
        uriOrBookmark: 'content://tree/manga',
        kind: ExternalRootKind.androidSaf,
      );
      await db.upsertMountedRoot(root);

      final summary = await safScanner.scanRoot(root);
      expect(summary.added, 1);
      // 仅应读取魔数/EOCD/中央目录与第 1 页封面，绝不逐页读取全部 25 页（若逐页嗅探至少 >50 次）。
      expect(fakeBridge.readRangeCalls, lessThan(12));
    });

    test('单本扫描抛 TimeoutException / PlatformException / StateError 时仅计 failed 不中断整次扫描', () async {
      final cbzBytes = _buildCbz(<String, List<int>>{
        '01.png': _fakePng(800, 1200),
      });
      final fakeBridge = _ThrowingSafBridge(
        entries: <ExternalTreeEntry>[
          const ExternalTreeEntry(
            uri: 'content://tree/mixed/01_timeout.cbz',
            relativePath: '01_timeout.cbz',
            name: '01_timeout.cbz',
            sizeBytes: 100,
            lastModifiedMs: 1,
            isDirectory: false,
          ),
          const ExternalTreeEntry(
            uri: 'content://tree/mixed/02_platform.cbz',
            relativePath: '02_platform.cbz',
            name: '02_platform.cbz',
            sizeBytes: 100,
            lastModifiedMs: 1,
            isDirectory: false,
          ),
          const ExternalTreeEntry(
            uri: 'content://tree/mixed/03_state.cbz',
            relativePath: '03_state.cbz',
            name: '03_state.cbz',
            sizeBytes: 100,
            lastModifiedMs: 1,
            isDirectory: false,
          ),
          ExternalTreeEntry(
            uri: 'content://tree/mixed/04_good.cbz',
            relativePath: '04_good.cbz',
            name: '04_good.cbz',
            sizeBytes: cbzBytes.length,
            lastModifiedMs: 1,
            isDirectory: false,
          ),
        ],
        errorsByUri: <String, Object>{
          'content://tree/mixed/01_timeout.cbz': TimeoutException('slow sd'),
          'content://tree/mixed/02_platform.cbz': PlatformException(
            code: 'IO_ERROR',
            message: 'saf failed',
          ),
          'content://tree/mixed/03_state.cbz': StateError('worker recycled'),
        },
        files: <String, Uint8List>{
          'content://tree/mixed/04_good.cbz': cbzBytes,
        },
      );
      final safScanner = ExternalDirectoryScanner(
        db: db,
        storage: LocalComicsStorage(rootResolver: () async => sandboxDir),
        bridge: fakeBridge,
        coverEncoder: (
          Uint8List raw, {
          required ReadingDirection direction,
        }) async => raw,
      );
      const root = MountedExternalRoot(
        id: 'root_resilient',
        displayName: 'Resilient',
        uriOrBookmark: 'content://tree/mixed',
        kind: ExternalRootKind.androidSaf,
      );
      await db.upsertMountedRoot(root);

      final summary = await safScanner.scanRoot(root);
      expect(summary.added, 1);
      expect(summary.failed, 3);
      expect((await db.mountedRootById(root.id))?.booksCount, 1);
    });

    test('扫描事件逐条给出新增 / 跳过 / 失败 / 移除与真实原因', () async {
      final good = File('${extDir.path}/good.cbz')
        ..writeAsBytesSync(
          _buildCbz(<String, List<int>>{'01.png': _fakePng(800, 1200)}),
        );
      File('${extDir.path}/broken.cbz').writeAsBytesSync(<int>[0x50, 0x4B]);
      final root = MountedExternalRoot(
        id: 'root_events',
        displayName: 'Comics',
        uriOrBookmark: extDir.path,
        kind: ExternalRootKind.localDirectory,
      );
      await db.upsertMountedRoot(root);

      final first = <ExternalScanEvent>[];
      final firstSummary = await scanner.scanRoot(root, onEvent: first.add);
      expect(firstSummary.added, 1);
      expect(firstSummary.failed, 1);

      final added = first.singleWhere(
        (ExternalScanEvent e) => e.kind == ExternalScanEventKind.added,
      );
      expect(added.name, 'good.cbz');
      expect(added.relativePath, 'good.cbz');
      expect(added.rootName, 'Comics');
      final failed = first.singleWhere(
        (ExternalScanEvent e) => e.kind == ExternalScanEventKind.failed,
      );
      expect(failed.name, 'broken.cbz');
      expect(failed.reason, ImportFailureReason.corrupted);

      final second = <ExternalScanEvent>[];
      final secondSummary = await scanner.scanRoot(root, onEvent: second.add);
      expect(secondSummary.skipped, 1);
      expect(
        second.where(
          (ExternalScanEvent e) =>
              e.kind == ExternalScanEventKind.skipped && e.name == 'good.cbz',
        ),
        hasLength(1),
      );

      good.deleteSync();
      final third = <ExternalScanEvent>[];
      final thirdSummary = await scanner.scanRoot(root, onEvent: third.add);
      expect(thirdSummary.removed, 1);
      final removed = third.singleWhere(
        (ExternalScanEvent e) => e.kind == ExternalScanEventKind.removed,
      );
      expect(removed.name, 'good');
      expect(removed.relativePath, 'good.cbz');
    });
  });
}

final class _FakeSafBridge extends ChannelExternalRootsBridge {
  _FakeSafBridge({required this.entries, required this.files});

  final List<ExternalTreeEntry> entries;
  final Map<String, Uint8List> files;
  int readRangeCalls = 0;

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
    readRangeCalls++;
    final data = files[uri]!;
    final end = (offset + length).clamp(0, data.length);
    return Uint8List.sublistView(data, offset, end);
  }
}

final class _ThrowingSafBridge extends _FakeSafBridge {
  _ThrowingSafBridge({
    required super.entries,
    required super.files,
    required this.errorsByUri,
  });

  final Map<String, Object> errorsByUri;

  @override
  Future<Uint8List?> readFileRange(
    String uri,
    int offset,
    int length, {
    MountedExternalRoot? root,
  }) async {
    final err = errorsByUri[uri];
    if (err != null) {
      throw err;
    }
    return super.readFileRange(uri, offset, length, root: root);
  }
}

final class _FakeNativePdfBridge implements NativePdfBridge {
  _FakeNativePdfBridge({this.onRender});

  final void Function(int width)? onRender;

  @override
  Future<PdfDocumentInfo> inspect(String filePath, {String? password}) async {
    return const PdfDocumentInfo(
      pageCount: 2,
      pages: <PdfPageMetrics>[
        PdfPageMetrics(pageNumber: 1, widthPt: 600, heightPt: 900),
        PdfPageMetrics(pageNumber: 2, widthPt: 600, heightPt: 900),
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
    return _fakePng(480, 720);
  }

  @override
  Future<void> closeDocument(String filePath) async {}
}
