import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/local/external_directory_scanner.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_reader_repository.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/remote_mount/mount_credential_store.dart';
import 'package:yomu/src/data/remote_mount/remote_mount_config.dart';
import 'package:yomu/src/data/remote_mount/smb/smb_mount_bridge.dart';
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

final class _FakeSmbBridge implements SmbBridge {
  _FakeSmbBridge({
    required this.reachableHosts,
    required this.entries,
    required this.filesByShareRelPath,
  });

  final Set<String> reachableHosts;
  final List<SmbEntryInfo> entries;
  final Map<String, Uint8List> filesByShareRelPath;
  final List<String> closedRoots = <String>[];

  void _ensureReachable(SmbConnectionParams params) {
    if (!reachableHosts.contains(params.host)) {
      throw ExternalRootException(
        ExternalRootErrorKind.networkUnreachable,
        'Unreachable ${params.host}',
      );
    }
  }

  @override
  Future<bool> testConnection(
    SmbConnectionParams params, {
    String remotePath = '/',
  }) async {
    _ensureReachable(params);
    return true;
  }

  @override
  Future<List<SmbShareInfo>> listShares(SmbConnectionParams params) async {
    _ensureReachable(params);
    return const <SmbShareInfo>[SmbShareInfo(name: 'Media')];
  }

  @override
  Future<List<SmbEntryInfo>> listDirectory(
    SmbConnectionParams params, {
    String remotePath = '/',
    bool recursive = false,
  }) async {
    _ensureReachable(params);
    return entries;
  }

  @override
  Future<int?> fileLength(
    SmbConnectionParams params,
    String relativePath,
  ) async {
    _ensureReachable(params);
    return filesByShareRelPath[relativePath]?.length;
  }

  @override
  Future<Uint8List?> readFileRange(
    SmbConnectionParams params,
    String relativePath,
    int offset,
    int length,
  ) async {
    _ensureReachable(params);
    final data = filesByShareRelPath[relativePath];
    if (data == null) return null;
    if (offset >= data.length) return Uint8List(0);
    final end = (offset + length).clamp(offset, data.length);
    return Uint8List.fromList(Uint8List.sublistView(data, offset, end));
  }

  @override
  Future<void> closeSession(String rootId) async {
    closedRoots.add(rootId);
  }
}

void main() {
  group('RM-06 SmbMountBridge 端到端扫描、流式读页与主备切换', () {
    test('buildSmbFileUri 与 extractSmbShareRelativePath 兼容中文与特殊字符', () {
      const cfg = SmbMountConfig(host: '192.168.1.10', shareName: 'Media');
      final uri = buildSmbFileUri(
        cfg,
        shareRelativePath: 'Comics/葬送的芙莉莲/Vol. 01.cbz',
      );
      expect(
        extractSmbShareRelativePath(uri, 'Media'),
        'Comics/葬送的芙莉莲/Vol. 01.cbz',
      );
    });

    test('主主机不可达时自动切换备用主机完成扫描与 CBZ 流式翻页，卸载释放连接', () async {
      final cbz = _buildCbz(const <String>['001.png', '002.png']);
      final fakeSmb = _FakeSmbBridge(
        reachableHosts: <String>{'nas.home.arpa'},
        entries: <SmbEntryInfo>[
          SmbEntryInfo(
            relativePath: 'Frieren/Vol.01.cbz',
            name: 'Vol.01.cbz',
            isDirectory: false,
            sizeBytes: cbz.length,
            lastModifiedMs: 1700000000000,
          ),
        ],
        filesByShareRelPath: <String, Uint8List>{
          'Comics/Frieren/Vol.01.cbz': cbz,
        },
      );

      final tempDir = Directory.systemTemp.createTempSync('yomu_rm06_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final db = LocalCatalogDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final storage = LocalComicsStorage(rootResolver: () async => tempDir);
      final creds = MountCredentialStore.inMemory();
      await creds.save(
        'root_smb_1',
        const MountCredentials(username: 'nasuser', password: 'pw'),
      );

      final bridge = SmbMountBridge(smb: fakeSmb, credentials: creds);
      const cfg = SmbMountConfig(
        host: '192.168.1.99', // 不可达主地址
        fallbackHost: 'nas.home.arpa', // 可达备用地址
        shareName: 'Media',
        remotePath: '/Comics',
      );
      final root = MountedExternalRoot(
        id: 'root_smb_1',
        displayName: 'Home SMB',
        uriOrBookmark: cfg.toCanonicalUri(),
        kind: ExternalRootKind.smb,
        configJson: cfg.toJsonString(),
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
      expect(summary.failed, 0);

      final book = (await db.booksForMountedRoot(root.id)).single;
      expect(book.storageKind, 'remote_zip');
      expect(book.pagesCount, 2);

      final readerRepo = LocalReaderRepository(
        db,
        storage,
        externalRoots: bridge,
      );
      addTearDown(readerRepo.dispose);
      expect(await readerRepo.pageImage(book.id, 2), _minimalPng());

      await bridge.releasePermission(root);
      expect(fakeSmb.closedRoots, <String>['root_smb_1']);
    });
  });
}
