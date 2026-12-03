import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/local/external_directory_scanner.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/local/local_catalog_query_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_reader_repository.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu/src/data/remote_mount/remote_book_offline_saver.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_platform/yomu_platform.dart';
import 'package:yomu_sync/yomu_sync.dart';

Uint8List _pngSeed(int seed) => Uint8List.fromList(<int>[
  137,
  80,
  78,
  71,
  13,
  10,
  26,
  10,
  0,
  0,
  0,
  13,
  73,
  72,
  68,
  82,
  0,
  0,
  0,
  1,
  0,
  0,
  0,
  1,
  8,
  2,
  0,
  0,
  0,
  144,
  119,
  83,
  222,
  seed & 0xFF,
]);

Uint8List _buildCbz(List<Uint8List> pages) {
  final out = BytesBuilder(copy: false);
  final cd = BytesBuilder(copy: false);
  for (var i = 0; i < pages.length; i++) {
    final data = pages[i];
    final offset = out.length;
    final nameBytes = utf8.encode('00${i + 1}.png');
    final lfh = ByteData(30)
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 0x0800, Endian.little)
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
    ..setUint16(8, pages.length, Endian.little)
    ..setUint16(10, pages.length, Endian.little)
    ..setUint32(12, cdBytes.length, Endian.little)
    ..setUint32(16, cdOffset, Endian.little);
  out.add(eocd.buffer.asUint8List());
  return out.takeBytes();
}

final class _OfflineToggleRemoteBridge implements ExternalRootsBridge {
  _OfflineToggleRemoteBridge(this.entries, this.files);

  final List<ExternalTreeEntry> entries;
  final Map<String, Uint8List> files;
  bool offline = false;

  @override
  Future<MountedExternalRoot?> pickDirectory() async => null;

  @override
  Future<List<ExternalTreeEntry>> listTree(MountedExternalRoot root) async =>
      entries;

  @override
  Future<bool> checkPermission(MountedExternalRoot root) async => !offline;

  @override
  Future<bool> ensureNomedia(MountedExternalRoot root) async => false;

  @override
  Future<int?> fileLength(String uri, {MountedExternalRoot? root}) async {
    if (offline) {
      throw const ExternalRootException(
        ExternalRootErrorKind.networkUnreachable,
      );
    }
    return files[uri]?.length;
  }

  @override
  Future<Uint8List?> readFileRange(
    String uri,
    int offset,
    int length, {
    MountedExternalRoot? root,
  }) async {
    if (offline) {
      throw const ExternalRootException(
        ExternalRootErrorKind.networkUnreachable,
      );
    }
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

void main() {
  group('RM-10 RemoteBookOfflineSaver 离线保存到本机沙盒', () {
    test('远程 CBZ 与散图目录保存至本机后保留 bookId/进度，且断网仍可完整翻页', () async {
      final tempDir = Directory.systemTemp.createTempSync('yomu_rm10_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final db = LocalCatalogDatabase(NativeDatabase.memory());
      final progressDb = ProgressDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      addTearDown(progressDb.close);
      final storage = LocalComicsStorage(rootResolver: () async => tempDir);

      final p1 = _pngSeed(11);
      final p2 = _pngSeed(22);
      final cbz = _buildCbz(<Uint8List>[p1, p2]);
      final fp1 = _pngSeed(33);
      final fp2 = _pngSeed(44);

      final bridge = _OfflineToggleRemoteBridge(
        <ExternalTreeEntry>[
          ExternalTreeEntry(
            uri: 'https://nas/A/Vol.01.cbz',
            relativePath: 'A/Vol.01.cbz',
            name: 'Vol.01.cbz',
            isDirectory: false,
            sizeBytes: cbz.length,
            lastModifiedMs: 1700000000000,
          ),
          ExternalTreeEntry(
            uri: 'https://nas/B/Ch01/001.png',
            relativePath: 'B/Ch01/001.png',
            name: '001.png',
            isDirectory: false,
            sizeBytes: fp1.length,
            lastModifiedMs: 1700000000000,
          ),
          ExternalTreeEntry(
            uri: 'https://nas/B/Ch01/002.png',
            relativePath: 'B/Ch01/002.png',
            name: '002.png',
            isDirectory: false,
            sizeBytes: fp2.length,
            lastModifiedMs: 1700000000000,
          ),
        ],
        <String, Uint8List>{
          'https://nas/A/Vol.01.cbz': cbz,
          'https://nas/B/Ch01/001.png': fp1,
          'https://nas/B/Ch01/002.png': fp2,
        },
      );
      const root = MountedExternalRoot(
        id: 'root_wd_save',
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
      await scanner.scanRoot(root);
      final books = await db.booksForMountedRoot(root.id);
      final cbzBook = books.firstWhere((b) => b.storageKind == 'remote_zip');
      final folderBook = books.firstWhere(
        (b) => b.storageKind == 'remote_folder',
      );

      // 先写入阅读进度
      await progressDb.enqueue(
        ProgressTarget(bookId: cbzBook.id, page: 2, completed: false),
        scope: kLocalSourceKey,
      );

      final saver = RemoteBookOfflineSaver(
        db: db,
        storage: storage,
        bridge: bridge,
      );
      expect(await saver.saveBookToLocalSandbox(cbzBook.id), isTrue);
      expect(await saver.saveBookToLocalSandbox(folderBook.id), isTrue);
      // 再次保存已是本机受管书应返回 false
      expect(await saver.saveBookToLocalSandbox(cbzBook.id), isFalse);

      // 彻底断网后仍可完整翻页，且进度保留
      bridge.offline = true;
      final savedCbz = (await db.localBookRowById(cbzBook.id))!;
      expect(savedCbz.storageKind, 'zip');
      expect(savedCbz.mountRootId, isNull);
      expect(
        (await progressDb.record(cbzBook.id, scope: kLocalSourceKey))?.page,
        2,
      );

      final savedFolder = (await db.localBookRowById(folderBook.id))!;
      expect(savedFolder.storageKind, 'folder');
      expect(savedFolder.mountRootId, isNull);

      final readerRepo = LocalReaderRepository(
        db,
        storage,
        externalRoots: bridge,
      );
      addTearDown(readerRepo.dispose);
      expect(await readerRepo.pageImage(cbzBook.id, 2), p2);
      expect(await readerRepo.pageImage(folderBook.id, 2), fp2);
    });

    test('单文件或散图目录发生短读/断流时抛错并保留远程源路径，绝不覆盖为损坏副本', () async {
      final tempDir = Directory.systemTemp.createTempSync('yomu_rm10_short_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final db = LocalCatalogDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final storage = LocalComicsStorage(rootResolver: () async => tempDir);

      final cbz = _buildCbz(<Uint8List>[_pngSeed(1), _pngSeed(2)]);
      final fp1 = _pngSeed(3);
      final fp2 = _pngSeed(4);

      final bridge = _TruncatingRemoteBridge(
        <ExternalTreeEntry>[
          ExternalTreeEntry(
            uri: 'https://nas/A/Vol.01.cbz',
            relativePath: 'A/Vol.01.cbz',
            name: 'Vol.01.cbz',
            isDirectory: false,
            sizeBytes: cbz.length,
            lastModifiedMs: 1700000000000,
          ),
          ExternalTreeEntry(
            uri: 'https://nas/B/Ch01/001.png',
            relativePath: 'B/Ch01/001.png',
            name: '001.png',
            isDirectory: false,
            sizeBytes: fp1.length,
            lastModifiedMs: 1700000000000,
          ),
          ExternalTreeEntry(
            uri: 'https://nas/B/Ch01/002.png',
            relativePath: 'B/Ch01/002.png',
            name: '002.png',
            isDirectory: false,
            sizeBytes: fp2.length,
            lastModifiedMs: 1700000000000,
          ),
        ],
        <String, Uint8List>{
          'https://nas/A/Vol.01.cbz': cbz,
          'https://nas/B/Ch01/001.png': fp1,
          'https://nas/B/Ch01/002.png': fp2,
        },
      );
      const root = MountedExternalRoot(
        id: 'root_wd_short',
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
      await scanner.scanRoot(root);
      final books = await db.booksForMountedRoot(root.id);
      final cbzBook = books.firstWhere((b) => b.storageKind == 'remote_zip');
      final folderBook = books.firstWhere(
        (b) => b.storageKind == 'remote_folder',
      );

      // 模拟下载过程中途返回空块（短读截断）
      bridge.truncateAfterBytes['https://nas/A/Vol.01.cbz'] = 64;
      bridge.truncateAfterBytes['https://nas/B/Ch01/002.png'] = 10;

      final saver = RemoteBookOfflineSaver(
        db: db,
        storage: storage,
        bridge: bridge,
        chunkBytes: 32,
      );

      await expectLater(
        saver.saveBookToLocalSandbox(cbzBook.id),
        throwsA(isA<Exception>()),
      );
      final cbzAfter = (await db.localBookRowById(cbzBook.id))!;
      expect(cbzAfter.storageKind, 'remote_zip');
      expect(cbzAfter.mountRootId, root.id);
      expect(cbzAfter.sourceRelativePath, 'A/Vol.01.cbz');
      final cbzDest = await storage.resolveFile(
        'books/${cbzBook.id.replaceAll(':', '_')}/comic.cbz',
      );
      expect(cbzDest.existsSync(), isFalse);
      expect(File('${cbzDest.path}.part').existsSync(), isFalse);

      await expectLater(
        saver.saveBookToLocalSandbox(folderBook.id),
        throwsA(isA<Exception>()),
      );
      final folderAfter = (await db.localBookRowById(folderBook.id))!;
      expect(folderAfter.storageKind, 'remote_folder');
      expect(folderAfter.mountRootId, root.id);
      expect(await db.localPagesForBook(folderBook.id), hasLength(2));
      final folderDest = await storage.resolveDirectory(
        'books/${folderBook.id.replaceAll(':', '_')}/pages',
      );
      expect(folderDest.existsSync(), isFalse);
    });
  });
}

final class _TruncatingRemoteBridge implements ExternalRootsBridge {
  _TruncatingRemoteBridge(this.entries, this.files);

  final List<ExternalTreeEntry> entries;
  final Map<String, Uint8List> files;
  final Map<String, int> truncateAfterBytes = <String, int>{};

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
    final data = files[uri];
    if (data == null) return null;
    final limit = truncateAfterBytes[uri] ?? data.length;
    if (offset >= limit) return Uint8List(0);
    final end = (offset + length).clamp(offset, limit);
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
