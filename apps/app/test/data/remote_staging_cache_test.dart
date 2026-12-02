import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/local/external_directory_scanner.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_reader_repository.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/remote_mount/remote_staging_cache.dart';
import 'package:yomu_platform/yomu_platform.dart';

final class _CountingRemoteBridge implements ExternalRootsBridge {
  _CountingRemoteBridge(this.entries, this.files);

  final List<ExternalTreeEntry> entries;
  final Map<String, Uint8List> files;
  int rangeCalls = 0;

  @override
  Future<MountedExternalRoot?> pickDirectory() async => null;

  @override
  Future<List<ExternalTreeEntry>> listTree(MountedExternalRoot root) async =>
      entries;

  @override
  Future<bool> checkPermission(MountedExternalRoot root) async => true;

  @override
  Future<bool> ensureNomedia(MountedExternalRoot root) async => false;

  @override
  Future<int?> fileLength(String uri, {MountedExternalRoot? root}) async =>
      files[uri]?.length;

  @override
  Future<Uint8List?> readFileRange(
    String uri,
    int offset,
    int length, {
    MountedExternalRoot? root,
  }) async {
    rangeCalls++;
    final data = files[uri];
    if (data == null) return null;
    if (offset >= data.length) return Uint8List(0);
    final end = (offset + length).clamp(offset, data.length);
    return Uint8List.fromList(Uint8List.sublistView(data, offset, end));
  }

  @override
  Future<bool> triggerCloudDownload(
    String uri, {
    MountedExternalRoot? root,
  }) async => false;

  @override
  Future<void> releasePermission(MountedExternalRoot root) async {}
}

final class _FakePdfBridge implements NativePdfBridge {
  final List<String> inspectedPaths = <String>[];

  @override
  Future<PdfDocumentInfo> inspect(String filePath, {String? password}) async {
    inspectedPaths.add(filePath);
    return const PdfDocumentInfo(
      pageCount: 3,
      pages: <PdfPageMetrics>[
        PdfPageMetrics(pageNumber: 1, widthPt: 600, heightPt: 900),
        PdfPageMetrics(pageNumber: 2, widthPt: 600, heightPt: 900),
        PdfPageMetrics(pageNumber: 3, widthPt: 600, heightPt: 900),
      ],
      outline: <PdfOutlineItem>[
        PdfOutlineItem(title: 'Chapter 1', startPage: 1),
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
  }) async => Uint8List.fromList(<int>[pageNumber, 1, 2, 3]);

  @override
  Future<void> closeDocument(String filePath) async {}
}

void main() {
  group('RM-08 远程 PDF/CBR/CB7 扫描零下载与按需暂存缓存', () {
    test('扫描期对远程 PDF/CBR/CB7 零读取建轻量索引，首次打开暂存并回填页表，二次打开 0 网络', () async {
      final tempDir = Directory.systemTemp.createTempSync('yomu_rm08_');
      final stagingDir = Directory('${tempDir.path}/staging')..createSync();
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final db = LocalCatalogDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final storage = LocalComicsStorage(rootResolver: () async => tempDir);
      final staging = RemoteStagingCache(
        directoryResolver: () async => stagingDir,
        maxTotalBytes: 64 * 1024,
        chunkBytes: 1024,
      );

      final fakePdfBytes = Uint8List.fromList(List<int>.filled(4096, 0x25));
      final fakeCb7Bytes = Uint8List.fromList(List<int>.filled(2048, 0x37));
      final bridge = _CountingRemoteBridge(
        <ExternalTreeEntry>[
          ExternalTreeEntry(
            uri: 'https://nas/Books/Artbook.pdf',
            relativePath: 'Books/Artbook.pdf',
            name: 'Artbook.pdf',
            isDirectory: false,
            sizeBytes: fakePdfBytes.length,
            lastModifiedMs: 1700000000000,
          ),
          ExternalTreeEntry(
            uri: 'https://nas/Books/Classic.cb7',
            relativePath: 'Books/Classic.cb7',
            name: 'Classic.cb7',
            isDirectory: false,
            sizeBytes: fakeCb7Bytes.length,
            lastModifiedMs: 1700000000000,
          ),
        ],
        <String, Uint8List>{
          'https://nas/Books/Artbook.pdf': fakePdfBytes,
          'https://nas/Books/Classic.cb7': fakeCb7Bytes,
        },
      );
      const root = MountedExternalRoot(
        id: 'root_remote_pdf',
        displayName: 'NAS',
        uriOrBookmark: 'https://nas',
        kind: ExternalRootKind.webdav,
      );
      await db.upsertMountedRoot(root);

      final scanner = ExternalDirectoryScanner(
        db: db,
        storage: storage,
        bridge: bridge,
        coverEncoder: (bytes, {required direction}) async => bytes,
      );
      final summary = await scanner.scanRoot(root);
      expect(summary.added, 2);
      // 扫描期零网络下载！
      expect(bridge.rangeCalls, 0);

      final books = await db.booksForMountedRoot(root.id);
      final pdfBook = books.firstWhere((b) => b.storageKind == 'remote_pdf');
      final cb7Book = books.firstWhere((b) => b.storageKind == 'remote_cb7');
      expect(pdfBook.pagesCount, 0);
      expect(cb7Book.pagesCount, 0);

      // 首次打开 PDF：流式暂存到本地磁盘并回填 3 页与章节目录
      final pdfBridge = _FakePdfBridge();
      final repo = LocalReaderRepository(
        db,
        storage,
        externalRoots: bridge,
        pdfBridge: pdfBridge,
        stagingCache: staging,
      );
      addTearDown(repo.dispose);

      final pages = await repo.pages(pdfBook.id);
      expect(pages, hasLength(3));
      expect(bridge.rangeCalls, 4); // 4096 / 1024 = 4 chunks
      expect(pdfBridge.inspectedPaths.single, startsWith(stagingDir.path));
      expect((await db.localBookRowById(pdfBook.id))?.pagesCount, 3);

      // 销毁后重新打开：直接命中本地暂存文件，0 网络请求
      await repo.dispose();
      final callsBeforeSecondOpen = bridge.rangeCalls;
      final repo2 = LocalReaderRepository(
        db,
        storage,
        externalRoots: bridge,
        pdfBridge: pdfBridge,
        stagingCache: staging,
      );
      addTearDown(repo2.dispose);
      expect(
        await repo2.pageImage(pdfBook.id, 2),
        Uint8List.fromList(<int>[2, 1, 2, 3]),
      );
      expect(bridge.rangeCalls, callsBeforeSecondOpen);

      // LRU 超预算淘汰最旧文件
      final smallCache = RemoteStagingCache(
        directoryResolver: () async => stagingDir,
        maxTotalBytes: 3000,
        chunkBytes: 1024,
      );
      final staged2 = await smallCache.ensureStaged(
        bridge: bridge,
        root: root,
        bookId: cb7Book.id,
        remoteUri: cb7Book.relativePath,
        extension: 'cb7',
        knownSizeBytes: fakeCb7Bytes.length,
      );
      expect(await staged2.exists(), isTrue);
      // 旧的 4096B PDF 文件被淘汰以维持 ≤ 3000B 预算
      final remainingFiles = stagingDir.listSync().whereType<File>().toList();
      expect(remainingFiles, hasLength(1));
      expect(
        remainingFiles.single.path.replaceAll(r'\', '/'),
        staged2.path.replaceAll(r'\', '/'),
      );

      // 卸载清理该根暂存文件
      await smallCache.clearRoot(root.id);
      expect(stagingDir.listSync().whereType<File>(), isEmpty);
    });
  });
}
