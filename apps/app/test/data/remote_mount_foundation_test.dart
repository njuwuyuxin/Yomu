import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/local/external_directory_scanner.dart';
import 'package:yomu/src/data/local/external_roots_dao.dart';
import 'package:yomu/src/data/local/local_catalog_database.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu/src/data/remote_mount/composite_external_roots_bridge.dart';
import 'package:yomu/src/data/remote_mount/mount_credential_store.dart';
import 'package:yomu/src/data/remote_mount/remote_mount_config.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_platform/yomu_platform.dart';
import 'package:yomu_sync/yomu_sync.dart';

Uint8List _minimalPng() {
  return Uint8List.fromList(const <int>[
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
}

Uint8List _buildSimpleCbz(String pageName) {
  final nameBytes = utf8.encode(pageName);
  final data = _minimalPng();
  final out = BytesBuilder(copy: false);

  final lfh = ByteData(30)
    ..setUint32(0, 0x04034b50, Endian.little)
    ..setUint16(4, 20, Endian.little)
    ..setUint16(6, 0x0800, Endian.little)
    ..setUint16(8, 0, Endian.little)
    ..setUint32(18, data.length, Endian.little)
    ..setUint32(22, data.length, Endian.little)
    ..setUint16(26, nameBytes.length, Endian.little)
    ..setUint16(28, 0, Endian.little);
  out
    ..add(lfh.buffer.asUint8List())
    ..add(nameBytes)
    ..add(data);

  final cdOffset = out.length;
  final cdfh = ByteData(46)
    ..setUint32(0, 0x02014b50, Endian.little)
    ..setUint16(4, 20, Endian.little)
    ..setUint16(6, 20, Endian.little)
    ..setUint16(8, 0x0800, Endian.little)
    ..setUint16(10, 0, Endian.little)
    ..setUint32(20, data.length, Endian.little)
    ..setUint32(24, data.length, Endian.little)
    ..setUint16(28, nameBytes.length, Endian.little)
    ..setUint32(42, 0, Endian.little);
  out
    ..add(cdfh.buffer.asUint8List())
    ..add(nameBytes);
  final cdSize = out.length - cdOffset;

  final eocd = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint16(8, 1, Endian.little)
    ..setUint16(10, 1, Endian.little)
    ..setUint32(12, cdSize, Endian.little)
    ..setUint32(16, cdOffset, Endian.little);
  out.add(eocd.buffer.asUint8List());
  return out.takeBytes();
}

final class _FakeRemoteBridge implements ExternalRootsBridge {
  _FakeRemoteBridge({required this.entries, required this.files});

  List<ExternalTreeEntry> entries;
  Map<String, Uint8List> files;
  ExternalRootException? listError;
  Duration readDelay = Duration.zero;
  int readCalls = 0;
  int maxConcurrentReads = 0;
  int _activeReads = 0;
  bool released = false;

  @override
  Future<MountedExternalRoot?> pickDirectory() async => null;

  @override
  Future<List<ExternalTreeEntry>> listTree(MountedExternalRoot root) async {
    final err = listError;
    if (err != null) throw err;
    return entries;
  }

  @override
  Future<bool> checkPermission(MountedExternalRoot root) async =>
      listError == null;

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
    _activeReads++;
    if (_activeReads > maxConcurrentReads) maxConcurrentReads = _activeReads;
    try {
      if (readDelay > Duration.zero) {
        await Future<void>.delayed(readDelay);
      }
      final bytes = files[uri];
      if (bytes == null) return null;
      if (offset >= bytes.length) return Uint8List(0);
      final end = (offset + length).clamp(offset, bytes.length);
      return Uint8List.fromList(Uint8List.sublistView(bytes, offset, end));
    } finally {
      _activeReads--;
    }
  }

  @override
  Future<bool> triggerCloudDownload(
    String uri, {
    MountedExternalRoot? root,
  }) async => false;

  @override
  Future<void> releasePermission(MountedExternalRoot root) async {
    released = true;
  }
}

void main() {
  group('RM-02 RemoteMountConfig & MountCredentialStore', () {
    test('WebDavMountConfig 剥离 URL 凭据并安全往返 JSON', () {
      final cfg = WebDavMountConfig(
        primaryUrl: 'https://user:secret@nas.local:5006/',
        fallbackUrl: 'https://admin:123@wan.example.com/dav/',
        remotePath: '/Comics/../Manga//Frieren/',
        certificateFingerprint: 'a' * 64,
      );
      final raw = cfg.toJsonString();
      expect(raw, isNot(contains('secret')));
      expect(raw, isNot(contains('123')));

      final parsed = WebDavMountConfig.tryParse(raw)!;
      expect(parsed.primaryUrl, 'https://nas.local:5006/');
      expect(parsed.fallbackUrl, 'https://wan.example.com/dav/');
      expect(parsed.remotePath, '/Comics/Manga/Frieren');
      expect(parsed.certificateFingerprint, 'a' * 64);
      expect(
        parsed.toCanonicalUri(),
        'https://nas.local:5006/Comics/Manga/Frieren',
      );
    });

    test('SmbMountConfig 序列化与 smb:// 规范地址往返一致', () {
      const cfg = SmbMountConfig(
        host: '192.168.1.20',
        port: 445,
        fallbackHost: 'nas.home.arpa',
        shareName: 'Media',
        domain: 'WORKGROUP',
        remotePath: r'\Comics\JP\',
      );
      final parsed = SmbMountConfig.tryParse(cfg.toJsonString())!;
      expect(parsed.host, '192.168.1.20');
      expect(parsed.fallbackHost, 'nas.home.arpa');
      expect(parsed.shareName, 'Media');
      expect(parsed.domain, 'WORKGROUP');
      expect(parsed.remotePath, '/Comics/JP');
      expect(parsed.toCanonicalUri(), 'smb://192.168.1.20/Media/Comics/JP');
    });

    test('MountCredentialStore 存取与匿名自动清理', () async {
      final store = MountCredentialStore.inMemory();
      expect((await store.read('r1')).isAnonymous, isTrue);

      await store.save(
        'r1',
        const MountCredentials(username: 'alice', password: 'pw'),
      );
      expect(
        await store.read('r1'),
        const MountCredentials(username: 'alice', password: 'pw'),
      );

      await store.save('r1', const MountCredentials());
      expect((await store.read('r1')).isAnonymous, isTrue);
    });
  });

  group('RM-02 CompositeExternalRootsBridge & 安全扫描器', () {
    test('CompositeExternalRootsBridge 按 root.kind 正确路由到对应桥接', () async {
      final local = _FakeRemoteBridge(
        entries: const <ExternalTreeEntry>[],
        files: <String, Uint8List>{},
      );
      final webdav = _FakeRemoteBridge(
        entries: const <ExternalTreeEntry>[
          ExternalTreeEntry(
            uri: 'https://nas/Vol1.cbz',
            relativePath: 'Vol1.cbz',
            name: 'Vol1.cbz',
            isDirectory: false,
          ),
        ],
        files: <String, Uint8List>{},
      );
      final router = CompositeExternalRootsBridge(local: local, webdav: webdav);

      const wdRoot = MountedExternalRoot(
        id: 'wd_1',
        displayName: 'NAS',
        uriOrBookmark: 'https://nas',
        kind: ExternalRootKind.webdav,
      );
      const smbRoot = MountedExternalRoot(
        id: 'smb_1',
        displayName: 'LAN',
        uriOrBookmark: 'smb://192.168.1.10/Share',
        kind: ExternalRootKind.smb,
      );

      expect(await router.listTree(wdRoot), hasLength(1));
      expect(await router.ensureNomedia(wdRoot), isFalse);
      await expectLater(
        router.listTree(smbRoot),
        throwsA(
          isA<ExternalRootException>().having(
            (e) => e.kind,
            'kind',
            ExternalRootErrorKind.unsupported,
          ),
        ),
      );
    });

    test('断网抛 ExternalRootException 时绝不删除已有书库索引与阅读进度', () async {
      final tempDir = Directory.systemTemp.createTempSync('yomu_rm02_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final db = LocalCatalogDatabase(NativeDatabase.memory());
      final progressDb = ProgressDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      addTearDown(progressDb.close);
      final storage = LocalComicsStorage(rootResolver: () async => tempDir);

      final cbz = _buildSimpleCbz('001.png');
      final bridge = _FakeRemoteBridge(
        entries: <ExternalTreeEntry>[
          ExternalTreeEntry(
            uri: 'https://nas.local/Frieren/Vol.01.cbz',
            relativePath: 'Frieren/Vol.01.cbz',
            name: 'Vol.01.cbz',
            isDirectory: false,
            sizeBytes: cbz.length,
            lastModifiedMs: 1700000000000,
            etag: '"v1"',
          ),
        ],
        files: <String, Uint8List>{'https://nas.local/Frieren/Vol.01.cbz': cbz},
      );
      final root = MountedExternalRoot(
        id: 'root_wd_1',
        displayName: 'Home NAS',
        uriOrBookmark: 'https://nas.local',
        kind: ExternalRootKind.webdav,
        configJson: const WebDavMountConfig(primaryUrl: 'https://nas.local')
            .toJsonString(),
      );
      await db.upsertMountedRoot(root);

      final scanner = ExternalDirectoryScanner(
        db: db,
        progressDb: progressDb,
        storage: storage,
        bridge: bridge,
        coverEncoder: (bytes, {required direction}) async => bytes,
      );

      final first = await scanner.scanRoot(root);
      expect(first.added, 1);
      final booksAfterFirst = await db.booksForMountedRoot(root.id);
      expect(booksAfterFirst, hasLength(1));
      final bookId = booksAfterFirst.single.id;
      expect(booksAfterFirst.single.storageKind, 'remote_zip');
      expect(booksAfterFirst.single.sourceEtag, '"v1"');

      // 模拟用户已读进度
      await progressDb.enqueue(
        ProgressTarget(bookId: bookId, page: 1, completed: false),
        scope: kLocalSourceKey,
      );

      // 相同 etag 二次扫描零读取跳过
      final readsBeforeSkip = bridge.readCalls;
      final second = await scanner.scanRoot(root);
      expect(second.skipped, 1);
      expect(bridge.readCalls, readsBeforeSkip);

      // etag 变更触发原位更新但保留 bookId 与阅读进度
      bridge.entries = <ExternalTreeEntry>[
        ExternalTreeEntry(
          uri: 'https://nas.local/Frieren/Vol.01.cbz',
          relativePath: 'Frieren/Vol.01.cbz',
          name: 'Vol.01.cbz',
          isDirectory: false,
          sizeBytes: cbz.length,
          lastModifiedMs: 1700000000000,
          etag: '"v2"',
        ),
      ];
      final third = await scanner.scanRoot(root);
      expect(third.updated, 1);
      expect((await db.booksForMountedRoot(root.id)).single.id, bookId);
      expect(
        (await progressDb.record(bookId, scope: kLocalSourceKey))?.page,
        1,
      );

      // 断网抛出 ExternalRootException：必须保留全部索引与阅读进度，绝不误删！
      bridge.listError = const ExternalRootException(
        ExternalRootErrorKind.networkUnreachable,
        'Offline',
      );
      await expectLater(
        scanner.scanRoot(root),
        throwsA(isA<ExternalRootException>()),
      );
      expect(await db.booksForMountedRoot(root.id), hasLength(1));
      expect(
        (await progressDb.record(bookId, scope: kLocalSourceKey))?.page,
        1,
      );
    });

    test('扫描中途取消保留已入库断点，且绝不删除未扫描到的旧书；远程根启用有界并发', () async {
      final tempDir = Directory.systemTemp.createTempSync('yomu_rm02_cancel_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final db = LocalCatalogDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final storage = LocalComicsStorage(rootResolver: () async => tempDir);

      final cbz = _buildSimpleCbz('001.png');
      final entries = <ExternalTreeEntry>[
        for (var i = 1; i <= 5; i++)
          ExternalTreeEntry(
            uri: 'https://nas.local/S/Vol.0$i.cbz',
            relativePath: 'S/Vol.0$i.cbz',
            name: 'Vol.0$i.cbz',
            isDirectory: false,
            sizeBytes: cbz.length,
            lastModifiedMs: 1700000000000 + i,
          ),
      ];
      final bridge = _FakeRemoteBridge(
        entries: entries,
        files: <String, Uint8List>{for (final e in entries) e.uri: cbz},
      )..readDelay = const Duration(milliseconds: 15);

      const root = MountedExternalRoot(
        id: 'root_wd_2',
        displayName: 'NAS 2',
        uriOrBookmark: 'https://nas.local',
        kind: ExternalRootKind.webdav,
      );
      await db.upsertMountedRoot(root);

      final scanner = ExternalDirectoryScanner(
        db: db,
        storage: storage,
        bridge: bridge,
        coverEncoder: (bytes, {required direction}) async => bytes,
      );

      // 并发扫描全部 5 本
      final full = await scanner.scanRoot(root, concurrency: 3);
      expect(full.added, 5);
      expect(full.cancelled, isFalse);
      expect(bridge.maxConcurrentReads, greaterThanOrEqualTo(2));

      // 再次扫描中途取消：保留所有 5 本，绝不误删
      final token = ScanCancellationToken();
      final cancelled = await scanner.scanRoot(
        root,
        cancelToken: token,
        concurrency: 1,
        onProgress: (p) {
          if (p.scanned >= 1) token.cancel();
        },
      );
      expect(cancelled.cancelled, isTrue);
      expect(cancelled.removed, 0);
      expect(await db.booksForMountedRoot(root.id), hasLength(5));
    });
  });
}
