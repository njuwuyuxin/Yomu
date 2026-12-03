import 'dart:async';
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

    test('远程暂存遇到短读/空块或未知长度时立即报错清理 .part，不落盘截断文件', () async {
      final tempDir = Directory.systemTemp.createTempSync('yomu_rm08_short_');
      final stagingDir = Directory('${tempDir.path}/staging')..createSync();
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final fullBytes = Uint8List.fromList(List<int>.filled(4096, 0x41));
      final bridge = _ShortReadBridge(<String, Uint8List>{
        'https://nas/Books/Short.pdf': fullBytes,
      }, truncateAfter: 1500);
      const root = MountedExternalRoot(
        id: 'root_short_stage',
        displayName: 'NAS',
        uriOrBookmark: 'https://nas',
        kind: ExternalRootKind.webdav,
      );
      final cache = RemoteStagingCache(
        directoryResolver: () async => stagingDir,
        chunkBytes: 1024,
      );

      // 1) 短读截断（1500 / 4096 后返回空块）必须抛错，且不能留下任何目标或 .part 文件
      await expectLater(
        cache.ensureStaged(
          bridge: bridge,
          root: root,
          bookId: 'local:b_short',
          remoteUri: 'https://nas/Books/Short.pdf',
          extension: 'pdf',
          knownSizeBytes: fullBytes.length,
        ),
        throwsA(isA<Exception>()),
      );
      expect(stagingDir.listSync().whereType<File>(), isEmpty);

      // 2) 未知文件长度（knownSizeBytes=null 且 fileLength=null）同样拒绝落盘
      await expectLater(
        cache.ensureStaged(
          bridge: bridge,
          root: root,
          bookId: 'local:b_unknown',
          remoteUri: 'https://nas/Books/Unknown.pdf',
          extension: 'pdf',
        ),
        throwsA(isA<Exception>()),
      );
      expect(stagingDir.listSync().whereType<File>(), isEmpty);

      // 3) 恢复完整读取（即便每次返回子分片 512B < chunkBytes=1024）也必须拼齐 4096B 并落盘
      bridge
        ..truncateAfter = null
        ..maxReplyBytes = 512;
      final staged = await cache.ensureStaged(
        bridge: bridge,
        root: root,
        bookId: 'local:b_short',
        remoteUri: 'https://nas/Books/Short.pdf',
        extension: 'pdf',
        knownSizeBytes: fullBytes.length,
      );
      expect(staged.lengthSync(), fullBytes.length);
      expect(staged.readAsBytesSync(), fullBytes);
    });

    test('LRU 淘汰与 clearAll/clearRoot 均保护活跃 pin 文件与在途 _inFlight 下载', () async {
      final tempDir = Directory.systemTemp.createTempSync('yomu_rm08_pin_');
      final stagingDir = Directory('${tempDir.path}/staging')..createSync();
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final bytesA = Uint8List.fromList(List<int>.filled(2048, 0x11));
      final bytesB = Uint8List.fromList(List<int>.filled(2048, 0x22));
      final bytesC = Uint8List.fromList(List<int>.filled(2048, 0x33));
      final gate = Completer<void>();
      final firstChunkStarted = Completer<void>();

      final bridge = _GatedRemoteBridge(
        <String, Uint8List>{
          'https://nas/A.pdf': bytesA,
          'https://nas/B.pdf': bytesB,
          'https://nas/C.pdf': bytesC,
        },
        gatedUri: 'https://nas/C.pdf',
        onGatedReadStart: () {
          if (!firstChunkStarted.isCompleted) firstChunkStarted.complete();
        },
        gate: gate.future,
      );
      const root = MountedExternalRoot(
        id: 'root_pin_test',
        displayName: 'NAS',
        uriOrBookmark: 'https://nas',
        kind: ExternalRootKind.webdav,
      );

      final cache = RemoteStagingCache(
        directoryResolver: () async => stagingDir,
        maxTotalBytes: 2500,
        chunkBytes: 1024,
      );

      // 1) A 被 pin（模拟阅读器正在打开），随后暂存 B 超过预算（4096 > 2500）：A 不得被淘汰。
      final fileA = await cache.ensureStaged(
        bridge: bridge,
        root: root,
        bookId: 'local:bA',
        remoteUri: 'https://nas/A.pdf',
        extension: 'pdf',
        knownSizeBytes: bytesA.length,
        pin: true,
      );
      final fileB = await cache.ensureStaged(
        bridge: bridge,
        root: root,
        bookId: 'local:bB',
        remoteUri: 'https://nas/B.pdf',
        extension: 'pdf',
        knownSizeBytes: bytesB.length,
      );
      expect(fileA.existsSync(), isTrue);
      expect(fileB.existsSync(), isTrue);

      // 2) C 开始在途下载并在首个分片处挂起，期间调用 clearRoot：
      //    - 非活跃的 B 立即删除；
      //    - pin 中的 A 保留直至 unpin；
      //    - 在途的 C 恢复后自行中止并清理 .part，不留残文件。
      final stagingC = cache.ensureStaged(
        bridge: bridge,
        root: root,
        bookId: 'local:bC',
        remoteUri: 'https://nas/C.pdf',
        extension: 'pdf',
        knownSizeBytes: bytesC.length,
      );
      await firstChunkStarted.future;

      await cache.clearRoot(root.id);
      expect(fileB.existsSync(), isFalse);
      expect(fileA.existsSync(), isTrue);

      gate.complete();
      await expectLater(stagingC, throwsA(isA<Exception>()));
      expect(
        stagingDir
            .listSync()
            .whereType<File>()
            .map((f) => f.path.replaceAll(r'\', '/'))
            .toList(),
        <String>[fileA.path.replaceAll(r'\', '/')],
      );

      // 3) 阅读器关闭释放 pin 后，A 自动延迟回收，暂存目录彻底清空。
      await cache.unpin(fileA.path);
      expect(fileA.existsSync(), isFalse);
      expect(stagingDir.listSync().whereType<File>(), isEmpty);
    });
  });
}

final class _GatedRemoteBridge implements ExternalRootsBridge {
  _GatedRemoteBridge(
    this.files, {
    required this.gatedUri,
    required this.onGatedReadStart,
    required this.gate,
  });

  final Map<String, Uint8List> files;
  final String gatedUri;
  final void Function() onGatedReadStart;
  final Future<void> gate;

  @override
  Future<MountedExternalRoot?> pickDirectory() async => null;

  @override
  Future<List<ExternalTreeEntry>> listTree(MountedExternalRoot root) async =>
      const <ExternalTreeEntry>[];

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
    if (uri == gatedUri && offset == 0) {
      onGatedReadStart();
      await gate;
    }
    final data = files[uri];
    if (data == null || offset >= data.length) return Uint8List(0);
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

final class _ShortReadBridge implements ExternalRootsBridge {
  _ShortReadBridge(this.files, {this.truncateAfter});

  final Map<String, Uint8List> files;
  int? truncateAfter;
  int? maxReplyBytes;

  @override
  Future<MountedExternalRoot?> pickDirectory() async => null;

  @override
  Future<List<ExternalTreeEntry>> listTree(MountedExternalRoot root) async =>
      const <ExternalTreeEntry>[];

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
    final data = files[uri];
    if (data == null) return null;
    final limit = truncateAfter ?? data.length;
    if (offset >= limit) return Uint8List(0);
    final reqLen = maxReplyBytes != null && maxReplyBytes! < length
        ? maxReplyBytes!
        : length;
    final end = (offset + reqLen).clamp(offset, limit);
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
