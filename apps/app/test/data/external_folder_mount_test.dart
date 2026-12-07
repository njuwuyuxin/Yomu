import 'dart:convert';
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
import 'package:yomu_platform/yomu_platform.dart';

Uint8List _pngWithSeed(int seed) => Uint8List.fromList(<int>[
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

final class _FakeFolderRemoteBridge implements ExternalRootsBridge {
  _FakeFolderRemoteBridge(this.entries, this.files);

  List<ExternalTreeEntry> entries;
  Map<String, Uint8List> files;
  int readCalls = 0;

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
    readCalls++;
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
  group('RM-09 外部挂载散图文件夹原位索引与按需读页', () {
    test('远程散图目录自动识别为 remote_folder，忽略纯侧车封面目录，支持增量更新保 bookId', () async {
      final tempDir = Directory.systemTemp.createTempSync('yomu_rm09_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final db = LocalCatalogDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final storage = LocalComicsStorage(rootResolver: () async => tempDir);

      final p1 = _pngWithSeed(1);
      final p2 = _pngWithSeed(2);
      final p3 = _pngWithSeed(3);
      final cover = _pngWithSeed(99);
      final xml = Uint8List.fromList(
        utf8.encode(
          '<ComicInfo><Series>Dungeon Meshi</Series><Title>Ch 01</Title></ComicInfo>',
        ),
      );

      final bridge = _FakeFolderRemoteBridge(
        <ExternalTreeEntry>[
          ExternalTreeEntry(
            uri: 'https://nas/DungeonMeshi/cover.jpg',
            relativePath: 'DungeonMeshi/cover.jpg',
            name: 'cover.jpg',
            isDirectory: false,
            sizeBytes: cover.length,
            lastModifiedMs: 1700000000000,
          ),
          ExternalTreeEntry(
            uri: 'https://nas/DungeonMeshi/Ch01/001.png',
            relativePath: 'DungeonMeshi/Ch01/001.png',
            name: '001.png',
            isDirectory: false,
            sizeBytes: p1.length,
            lastModifiedMs: 1700000000000,
          ),
          ExternalTreeEntry(
            uri: 'https://nas/DungeonMeshi/Ch01/002.png',
            relativePath: 'DungeonMeshi/Ch01/002.png',
            name: '002.png',
            isDirectory: false,
            sizeBytes: p2.length,
            lastModifiedMs: 1700000000000,
          ),
          ExternalTreeEntry(
            uri: 'https://nas/DungeonMeshi/Ch01/ComicInfo.xml',
            relativePath: 'DungeonMeshi/Ch01/ComicInfo.xml',
            name: 'ComicInfo.xml',
            isDirectory: false,
            sizeBytes: xml.length,
            lastModifiedMs: 1700000000000,
          ),
        ],
        <String, Uint8List>{
          'https://nas/DungeonMeshi/cover.jpg': cover,
          'https://nas/DungeonMeshi/Ch01/001.png': p1,
          'https://nas/DungeonMeshi/Ch01/002.png': p2,
          'https://nas/DungeonMeshi/Ch01/ComicInfo.xml': xml,
        },
      );
      const root = MountedExternalRoot(
        id: 'root_remote_folder',
        displayName: 'NAS Folders',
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

      final first = await scanner.scanRoot(root);
      expect(first.added, 1);
      final books = await db.booksForMountedRoot(root.id);
      expect(books, hasLength(1));
      final book = books.single;
      expect(book.storageKind, 'remote_folder');
      expect(book.pagesCount, 2);
      expect(book.name, 'Ch 01');
      final series = await db.localSeriesRowById(book.seriesId);
      expect(series?.title, 'Dungeon Meshi');

      // 按需读取第 2 页
      final repo = LocalReaderRepository(db, storage, externalRoots: bridge);
      addTearDown(repo.dispose);
      expect(await repo.pageImage(book.id, 2), p2);

      // 无变更二次扫描零读取跳过
      final readsBeforeSkip = bridge.readCalls;
      final second = await scanner.scanRoot(root);
      expect(second.skipped, 1);
      expect(bridge.readCalls, readsBeforeSkip);

      // 远程目录新增第 3 页后增量更新，保留原 bookId
      bridge.entries = <ExternalTreeEntry>[
        ...bridge.entries,
        ExternalTreeEntry(
          uri: 'https://nas/DungeonMeshi/Ch01/003.png',
          relativePath: 'DungeonMeshi/Ch01/003.png',
          name: '003.png',
          isDirectory: false,
          sizeBytes: p3.length,
          lastModifiedMs: 1700000001000,
        ),
      ];
      bridge.files['https://nas/DungeonMeshi/Ch01/003.png'] = p3;
      final third = await scanner.scanRoot(root);
      expect(third.updated, 1);
      final updatedBook = (await db.booksForMountedRoot(root.id)).single;
      expect(updatedBook.id, book.id);
      expect(updatedBook.pagesCount, 3);
    });

    test('本地普通目录挂载同样自动支持散图文件夹（ext_folder）', () async {
      final tempDir = Directory.systemTemp.createTempSync('yomu_rm09_local_');
      final storageDir = Directory('${tempDir.path}/storage')..createSync();
      final extDir = Directory('${tempDir.path}/ext/MyManga/Ch01')
        ..createSync(recursive: true);
      addTearDown(() => tempDir.deleteSync(recursive: true));

      File('${extDir.path}/001.png').writeAsBytesSync(_pngWithSeed(10));
      File('${extDir.path}/002.png').writeAsBytesSync(_pngWithSeed(20));

      final db = LocalCatalogDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final storage = LocalComicsStorage(rootResolver: () async => storageDir);
      final bridge = ChannelExternalRootsBridge();
      final root = MountedExternalRoot(
        id: 'root_local_folder',
        displayName: 'Local Ext',
        uriOrBookmark: '${tempDir.path}/ext',
        kind: ExternalRootKind.localDirectory,
      );
      await db.upsertMountedRoot(root);

      final scanner = ExternalDirectoryScanner(
        db: db,
        storage: storage,
        bridge: bridge,
        coverEncoder: (bytes, {required direction}) async => bytes,
      );
      final summary = await scanner.scanRoot(root);
      expect(summary.added, 1);
      final book = (await db.booksForMountedRoot(root.id)).single;
      expect(book.storageKind, 'ext_folder');
      expect(book.pagesCount, 2);

      final repo = LocalReaderRepository(db, storage, externalRoots: bridge);
      addTearDown(repo.dispose);
      expect(await repo.pageImage(book.id, 2), _pngWithSeed(20));
    });

    test('本地 SAF 外部散图目录（已落盘缺宽高）打开阅读器时自动补齐页尺寸', () async {
      final tempDir = Directory.systemTemp.createTempSync('yomu_saf_dims_');
      final storageDir = Directory('${tempDir.path}/storage')..createSync();
      addTearDown(() => tempDir.deleteSync(recursive: true));

      Uint8List pngWithDims(int w, int h) {
        final b = Uint8List.fromList(_pngWithSeed(1));
        ByteData.sublistView(b)
          ..setUint32(16, w)
          ..setUint32(20, h);
        return b;
      }

      final p1 = pngWithDims(800, 1200);
      final p2 = pngWithDims(1800, 1200);
      final bridge = _FakeFolderRemoteBridge(
        <ExternalTreeEntry>[
          ExternalTreeEntry(
            uri: 'content://tree/MyManga/Ch01/001.png',
            relativePath: 'MyManga/Ch01/001.png',
            name: '001.png',
            isDirectory: false,
            sizeBytes: p1.length,
            lastModifiedMs: 1700000000000,
          ),
          ExternalTreeEntry(
            uri: 'content://tree/MyManga/Ch01/002.png',
            relativePath: 'MyManga/Ch01/002.png',
            name: '002.png',
            isDirectory: false,
            sizeBytes: p2.length,
            lastModifiedMs: 1700000000000,
          ),
        ],
        <String, Uint8List>{
          'content://tree/MyManga/Ch01/001.png': p1,
          'content://tree/MyManga/Ch01/002.png': p2,
        },
      );

      final db = LocalCatalogDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final storage = LocalComicsStorage(rootResolver: () async => storageDir);
      const root = MountedExternalRoot(
        id: 'root_saf_folder',
        displayName: 'SAF Ext',
        uriOrBookmark: 'content://tree',
        kind: ExternalRootKind.androidSaf,
      );
      await db.upsertMountedRoot(root);

      final scanner = ExternalDirectoryScanner(
        db: db,
        storage: storage,
        bridge: bridge,
        coverEncoder: (bytes, {required direction}) async => bytes,
      );
      final summary = await scanner.scanRoot(root);
      expect(summary.added, 1);

      final book = (await db.booksForMountedRoot(root.id)).single;
      final repo = LocalReaderRepository(db, storage, externalRoots: bridge);
      addTearDown(repo.dispose);

      final pages = await repo.pages(book.id);
      expect(pages, hasLength(2));
      expect(pages[0].width, 800);
      expect(pages[0].height, 1200);
      expect(pages[1].width, 1800);
      expect(pages[1].height, 1200);
    });
  });
}
