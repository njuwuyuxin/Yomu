import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/cache/http_cache_database.dart';
import 'package:yomu/src/data/local/external_directory_scanner.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_reader_repository.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/remote_mount/remote_page_disk_cache.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu_platform/yomu_platform.dart';

Uint8List _minimalPng() => Uint8List.fromList(const <int>[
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
  0,
  0,
  0,
  12,
  73,
  68,
  65,
  84,
  8,
  215,
  99,
  248,
  207,
  192,
  0,
  0,
  3,
  1,
  1,
  0,
  24,
  221,
  141,
  176,
  0,
  0,
  0,
  0,
  73,
  69,
  78,
  68,
  174,
  66,
  96,
  130,
]);

Uint8List _buildCbz(List<String> names) {
  final data = _minimalPng();
  final out = BytesBuilder(copy: false);
  final cd = BytesBuilder(copy: false);
  for (final name in names) {
    final offset = out.length;
    final nameBytes = utf8.encode(name);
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
    ..setUint16(8, names.length, Endian.little)
    ..setUint16(10, names.length, Endian.little)
    ..setUint32(12, cdBytes.length, Endian.little)
    ..setUint32(16, cdOffset, Endian.little);
  out.add(eocd.buffer.asUint8List());
  return out.takeBytes();
}

final class _ToggleOfflineBridge implements ExternalRootsBridge {
  _ToggleOfflineBridge(this.uri, this.bytes);

  final String uri;
  final Uint8List bytes;
  bool offline = false;
  int rangeCalls = 0;

  @override
  Future<MountedExternalRoot?> pickDirectory() async => null;

  @override
  Future<List<ExternalTreeEntry>> listTree(MountedExternalRoot root) async =>
      <ExternalTreeEntry>[
        ExternalTreeEntry(
          uri: uri,
          relativePath: 'Series/Vol.1.cbz',
          name: 'Vol.1.cbz',
          isDirectory: false,
          sizeBytes: bytes.length,
          lastModifiedMs: 1700000000000,
        ),
      ];

  @override
  Future<bool> checkPermission(MountedExternalRoot root) async => !offline;

  @override
  Future<bool> ensureNomedia(MountedExternalRoot root) async => false;

  @override
  Future<int?> fileLength(String u, {MountedExternalRoot? root}) async =>
      offline
      ? throw const ExternalRootException(
          ExternalRootErrorKind.networkUnreachable,
        )
      : bytes.length;

  @override
  Future<Uint8List?> readFileRange(
    String u,
    int offset,
    int length, {
    MountedExternalRoot? root,
  }) async {
    if (offline) {
      throw const ExternalRootException(
        ExternalRootErrorKind.networkUnreachable,
        'Offline',
      );
    }
    rangeCalls++;
    if (offset >= bytes.length) return Uint8List(0);
    final end = (offset + length).clamp(offset, bytes.length);
    return Uint8List.fromList(Uint8List.sublistView(bytes, offset, end));
  }

  @override
  Future<bool> triggerCloudDownload(
    String u, {
    MountedExternalRoot? root,
  }) async => false;

  @override
  Future<void> releasePermission(MountedExternalRoot root) async {}
}

void main() {
  group('RM-04 RemotePageDiskCache 与断网回看', () {
    test('已读页落盘 komga_cache.sqlite 后断网重启阅读器仍可直接命中，卸载可按根清空', () async {
      final tempDir = Directory.systemTemp.createTempSync('yomu_rm04_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final db = LocalCatalogDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final cacheDb = HttpCacheDatabase(NativeDatabase.memory());
      addTearDown(cacheDb.close);
      final storage = LocalComicsStorage(rootResolver: () async => tempDir);
      final diskCache = DriftRemotePageDiskCache(cacheDb);

      final cbz = _buildCbz(const <String>['001.png', '002.png']);
      final bridge = _ToggleOfflineBridge('https://nas/Vol.1.cbz', cbz);
      const root = MountedExternalRoot(
        id: 'root_cache_1',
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
      final bookId = (await db.booksForMountedRoot(root.id)).single.id;

      // 首次在线读第 1 页并落盘缓存
      final repo1 = LocalReaderRepository(
        db,
        storage,
        externalRoots: bridge,
        remotePageCache: diskCache,
      );
      expect(await repo1.pageImage(bookId, 1), _minimalPng());
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await repo1.dispose();

      // 模拟断网且冷启动新阅读器仓库（内存 LRU 为空）
      bridge.offline = true;
      final callsBeforeOffline = bridge.rangeCalls;
      final repo2 = LocalReaderRepository(
        db,
        storage,
        externalRoots: bridge,
        remotePageCache: diskCache,
      );
      addTearDown(repo2.dispose);

      // 第 1 页命中磁盘缓存，0 网络请求
      expect(await repo2.pageImage(bookId, 1), _minimalPng());
      expect(bridge.rangeCalls, callsBeforeOffline);

      // 未缓存的第 2 页在断网时映射为"挂载目录连不上"（比笼统的"连不上服务器"更准确）
      await expectLater(
        repo2.pageImage(bookId, 2),
        throwsA(isA<MountUnavailableFailure>()),
      );

      // 卸载清理该根缓存后，磁盘命中消失
      await diskCache.clearRoot(root.id);
      expect(await diskCache.read(root.id, bookId, 1), isNull);
    });
  });
}
